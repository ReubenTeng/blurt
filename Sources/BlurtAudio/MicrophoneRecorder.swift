import AVFoundation
import AudioToolbox
import BlurtCore
import CoreAudio
import Foundation

public actor MicrophoneRecorder: AudioRecorder {
    private let deviceUID: String?
    private let capture = CaptureState()
    private var engine: AVAudioEngine?
    private var configurationObserver: ConfigurationObserver?
    private var deviceObserver: DeviceObserver?
    private var restartTask: Task<Void, Never>?
    private var engineGeneration = 0

    public init(deviceUID: String? = nil) {
        self.deviceUID = deviceUID
    }

    /// Keep the engine running so a new session can start without opening the device.
    public func prewarm() async throws {
        if MicrophonePermission.status == .notDetermined {
            guard await MicrophonePermission.request() else {
                throw BlurtError.permissionDenied(.microphone)
            }
        }
        guard MicrophonePermission.status == .authorized else {
            throw BlurtError.permissionDenied(.microphone)
        }
        if engine?.isRunning == true { return }
        if deviceObserver == nil {
            deviceObserver = DeviceObserver { [weak self] in
                Task { await self?.scheduleRestart() }
            }
        }
        try startEngine()
    }

    public func start() async throws -> AsyncStream<AudioEvent> {
        try await prewarm()
        return try capture.begin()
    }

    public func stop() async -> BlurtCore.AudioBuffer {
        capture.end(keepAudio: true)
    }

    public func cancel() async {
        _ = capture.end(keepAudio: false)
    }

    private func startEngine() throws {
        configurationObserver = nil
        engine?.stop()
        engine = nil
        engineGeneration += 1

        let replacement = AVAudioEngine()
        let input = replacement.inputNode
        if let deviceUID {
            guard var id = AudioDevices.deviceID(for: deviceUID), let unit = input.audioUnit else {
                throw BlurtError.other("The selected microphone is unavailable.")
            }
            let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                              kAudioUnitScope_Global, 0, &id,
                                              UInt32(MemoryLayout<AudioDeviceID>.size))
            guard status == noErr else {
                throw BlurtError.other("Cannot select the microphone (CoreAudio error \(status)).")
            }
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw BlurtError.noAudio }
        let capture = self.capture
        let generation = engineGeneration
        capture.setGeneration(generation)
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate / 30), format: nil) { buffer, _ in
            capture.receive(buffer, generation: generation)
        }

        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: replacement, queue: nil
        ) { [weak self] _ in
            Task { await self?.engineChanged(generation) }
        }
        let observation = ConfigurationObserver(observer)
        replacement.prepare()
        try replacement.start()
        engine = replacement
        configurationObserver = observation
    }

    private func engineChanged(_ generation: Int) {
        if generation == engineGeneration { scheduleRestart() }
    }

    private func restartIfNeeded() throws {
        try Task.checkCancellation()
        try startEngine()
    }

    private func scheduleRestart() {
        restartTask?.cancel()
        restartTask = Task { [weak self] in
            for _ in 0..<4 {
                do {
                    try await Task.sleep(for: .milliseconds(150))
                    guard let self, !Task.isCancelled else { return }
                    try await self.restartIfNeeded()
                    return
                } catch {
                    if Task.isCancelled { return }
                }
            }
        }
    }
}

private final class ConfigurationObserver {
    let token: any NSObjectProtocol

    init(_ token: any NSObjectProtocol) { self.token = token }

    deinit { NotificationCenter.default.removeObserver(token) }
}

private final class DeviceObserver {
    private let listener: AudioObjectPropertyListenerBlock
    private let queue = DispatchQueue(label: "BlurtAudio.DeviceObserver")

    init(changed: @escaping @Sendable () -> Void) {
        listener = { _, _ in changed() }
        var address = AudioDevices.defaultInputAddress
        AudioObjectAddPropertyListenerBlock(AudioDevices.systemObject, &address, queue, listener)
        address.mSelector = kAudioHardwarePropertyDevices
        AudioObjectAddPropertyListenerBlock(AudioDevices.systemObject, &address, queue, listener)
    }

    deinit {
        var address = AudioDevices.defaultInputAddress
        AudioObjectRemovePropertyListenerBlock(AudioDevices.systemObject, &address, queue, listener)
        address.mSelector = kAudioHardwarePropertyDevices
        AudioObjectRemovePropertyListenerBlock(AudioDevices.systemObject, &address, queue, listener)
    }
}

/// The tap and recorder actor share this state. All access holds the lock.
private final class CaptureState: @unchecked Sendable {
    private let lock = NSLock()
    private var generation = 0
    private var converter: AVAudioConverter?
    private var mono: AVAudioPCMBuffer?
    private var output: AVAudioPCMBuffer?
    private var recording: Recording?
    private let tapInput = TapInput()

    func setGeneration(_ generation: Int) {
        lock.withLock {
            self.generation = generation
            mono = nil
            converter = nil
            output = nil
        }
    }

    func begin() throws -> AsyncStream<AudioEvent> {
        try lock.withLock {
            guard recording == nil else { throw BlurtError.other("Recording is already active.") }
            converter?.reset()
            let (stream, continuation) = AsyncStream.makeStream(of: AudioEvent.self)
            recording = Recording(events: continuation)
            return stream
        }
    }

    func end(keepAudio: Bool) -> BlurtCore.AudioBuffer {
        let finished = lock.withLock {
            let finished = recording
            self.recording = nil
            return finished
        }
        return finished?.finish(keepAudio: keepAudio) ?? .empty
    }

    func receive(_ input: AVAudioPCMBuffer, generation: Int) {
        lock.withLock {
            guard generation == self.generation else { return }
            guard input.floatChannelData != nil else { return }
            if mono?.format.sampleRate != input.format.sampleRate
                || (mono?.frameCapacity ?? 0) < input.frameLength {
                mono = monoBuffer(for: input.format, capacity: max(input.frameCapacity, 4096))
                guard let mono else { return }
                converter = AVAudioConverter(from: mono.format, to: standardFormat())
                converter?.primeMethod = .none
                output = AVAudioPCMBuffer(pcmFormat: standardFormat(), frameCapacity: 4096)
            }
            guard let recording, let converter, let output, let mono else { return }
            let source = tapInput
            source.set(downmix(input, into: mono))
            defer { source.set(nil) }
            repeat {
                var error: NSError?
                let status = converter.convert(to: output, error: &error) { _, inputStatus in
                    source.take(status: inputStatus)
                }
                guard status == .haveData || status == .inputRanDry else { return }
                recording.append(samplePointer(output))
                if status == .inputRanDry || output.frameLength == 0 { return }
            } while true
        }
    }
}

/// Access only while holding the capture lock.
private final class Recording {
    private let events: AsyncStream<AudioEvent>.Continuation
    private var utterance = Utterance()
    private var chunkStart = 0
    private var levelStart = 0

    init(events: AsyncStream<AudioEvent>.Continuation) { self.events = events }

    deinit { events.finish() }

    func append(_ samples: UnsafeBufferPointer<Float>) {
        utterance.append(samples) { events.yield(.speech(isActive: $0)) }
        let end = utterance.samples.count
        while end - chunkStart >= 1_600 {
            emitChunk(through: chunkStart + 1_600)
        }
        while end - levelStart >= 533 {
            let levelEnd = levelStart + 533
            let rms = rmsLevel(utterance.samples[levelStart..<levelEnd])
            events.yield(.level(min(1, (rms * 4).squareRoot())))
            levelStart = levelEnd
        }
    }

    func finish(keepAudio: Bool) -> BlurtCore.AudioBuffer {
        defer { events.finish() }
        guard keepAudio else { return .empty }
        if chunkStart < utterance.samples.count {
            emitChunk(through: utterance.samples.count)
        }
        if utterance.speechIsActive { events.yield(.speech(isActive: false)) }
        return utterance.finish()
    }

    private func emitChunk(through end: Int) {
        events.yield(.chunk(.init(samples: Array(utterance.samples[chunkStart..<end]))))
        chunkStart = end
    }
}

/// The tap retains its buffer for the duration of synchronous conversion.
private final class TapInput: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: AVAudioPCMBuffer?

    func set(_ buffer: AVAudioPCMBuffer?) {
        lock.withLock { self.buffer = buffer }
    }

    func take(status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioPCMBuffer? {
        lock.withLock {
            let input = buffer
            buffer = nil
            status.pointee = input == nil ? .noDataNow : .haveData
            return input
        }
    }
}
