@preconcurrency import AVFoundation
import BlurtASR
import BlurtAudio
import BlurtCore

/// A meeting uses its own AVAudioEngine input node. Dictation keeps its own tap and recording state.
public actor LiveMeetingSession: MeetingSession {
    private enum State { case idle, starting, running, pausing, paused, finishing }
    private let transcriber: any Transcriber
    private var state = State.idle
    private var token = UUID()
    private var microphone: MeetingMicrophone?
    private var system: SystemAudioCapture?
    private var consumer: Task<Void, Never>?
    private var chunks: AsyncStream<Input>.Continuation?
    private var events: AsyncStream<MeetingEvent>.Continuation?
    private var pipeline: MeetingPipeline?
    private var finishTask: Task<MeetingTranscript, Error>?
    private var options = MeetingCaptureOptions()
    private var epoch = 0.0

    private struct Input: Sendable {
        var source: MeetingAudioSource
        var chunk: CaptureChunk
    }

    public init(transcriber: any Transcriber = ParakeetTranscriber()) {
        self.transcriber = transcriber
    }

    deinit {
        consumer?.cancel()
        chunks?.finish()
        finishTask?.cancel()
        events?.finish()
    }

    public func start(options: MeetingCaptureOptions) async throws -> AsyncStream<MeetingEvent> {
        guard state == .idle else { throw BlurtError.other("A meeting is already active.") }
        let current = UUID()
        token = current
        state = .starting
        do {
            if MicrophonePermission.status == .notDetermined { _ = await MicrophonePermission.request() }
            guard MicrophonePermission.status == .authorized else { throw BlurtError.permissionDenied(.microphone) }
            guard token == current else { throw CancellationError() }
            try await transcriber.prepare { _ in }
            try Task.checkCancellation()
            guard token == current else { throw CancellationError() }

            let (stream, events) = AsyncStream.makeStream(of: MeetingEvent.self, bufferingPolicy: .bufferingNewest(512))
            self.events = events
            self.options = options
            pipeline = try MeetingPipeline(transcriber: transcriber, options: options, events: events)
            epoch = ProcessInfo.processInfo.systemUptime
            try openCapture()
            state = .running
            return stream
        } catch {
            if token == current { reset() }
            throw error
        }
    }

    private func openCapture() throws {
        let (stream, chunks) = AsyncStream.makeStream(of: Input.self, bufferingPolicy: .bufferingNewest(256))
        let epoch = self.epoch
        let events = self.events
        let emit: @Sendable (MeetingAudioSource, CaptureChunk) -> Void = { source, chunk in
            let input = Input(source: source, chunk: .init(time: chunk.time - epoch, samples: chunk.samples))
            if case .dropped = chunks.yield(input) { events?.yield(.warning("Meeting audio samples were dropped.")) }
        }
        microphone = try MeetingMicrophone(deviceUID: options.inputDeviceUID) { emit(.microphone, $0) }
        self.chunks = chunks
        if let pipeline {
            consumer = Task {
                for await input in stream {
                    await pipeline.append(input.chunk, source: input.source)
                }
            }
        }

        if options.captureSystemAudio {
            do {
                system = try SystemAudioCapture(processBundleIDs: options.processBundleIDs, warn: {
                    events?.yield(.warning($0))
                }) { emit(.system, $0) }
            } catch {
                events?.yield(.warning("System audio is unavailable. Recording the microphone only. \(error.localizedDescription)"))
            }
        }
    }

    private func closeCapture() {
        microphone = nil
        system = nil
        chunks?.finish()
        chunks = nil
    }

    public func pause() async {
        guard state == .running else { return }
        let current = token
        state = .pausing
        closeCapture()
        await consumer?.value
        guard token == current, state == .pausing else { return }
        await pipeline?.flush()
        if token == current, state == .pausing { state = .paused }
    }

    public func resume() async {
        guard state == .paused else { return }
        do {
            try openCapture()
            state = .running
        } catch {
            events?.yield(.warning("Cannot resume meeting capture. \(error.localizedDescription)"))
        }
    }

    public func stop() async throws -> MeetingTranscript {
        if let finishTask { return try await finishTask.value }
        guard let pipeline, state == .running || state == .paused || state == .pausing else {
            throw BlurtError.other("No meeting is active.")
        }
        let current = token
        state = .finishing
        closeCapture()
        let duration = ProcessInfo.processInfo.systemUptime - epoch
        let task = Task { [consumer] in
            await consumer?.value
            return try await pipeline.finish(duration: duration)
        }
        finishTask = task
        defer { if token == current { reset() } }
        return try await task.value
    }

    public func cancel() async {
        guard state != .idle else { return }
        token = UUID()
        closeCapture()
        let current = token
        state = .finishing
        consumer?.cancel()
        await consumer?.value
        finishTask?.cancel()
        await pipeline?.cancel()
        _ = await finishTask?.result
        if token == current { reset() }
    }

    private func reset() {
        closeCapture()
        consumer = nil
        finishTask = nil
        events?.finish()
        events = nil
        pipeline = nil
        state = .idle
    }

    /// Feed two 16 kHz mono PCM files through the same VAD, ASR and speaker pipeline as live capture.
    public static func transcribeFiles(microphone: URL, system: URL, transcriber: any Transcriber = ParakeetTranscriber(),
                                       options: MeetingCaptureOptions = .init(),
                                       onEvent: @escaping @Sendable (MeetingEvent) -> Void = { _ in }) async throws -> MeetingTranscript {
        try await transcriber.prepare { _ in }
        let (stream, events) = AsyncStream.makeStream(of: MeetingEvent.self, bufferingPolicy: .bufferingNewest(512))
        defer { events.finish() }
        let pipeline = try MeetingPipeline(transcriber: transcriber, options: options, events: events)
        let consumer = Task { for await event in stream { onEvent(event) } }
        let mic = try AVAudioFile(forReading: microphone)
        let system = try AVAudioFile(forReading: system)
        let files: [(MeetingAudioSource, AVAudioFile)] = options.captureSystemAudio
            ? [(.microphone, mic), (.system, system)] : [(.microphone, mic)]
        let frameCount = files.map { $0.1.length }.max() ?? 0
        let duration = Double(frameCount) / 16_000
        do {
            for (_, file) in files {
                guard file.processingFormat.sampleRate == 16_000, file.processingFormat.channelCount == 1 else {
                    throw BlurtError.other("Meeting fixtures must be 16 kHz mono PCM.")
                }
            }
            for frame in stride(from: 0, to: Int(frameCount), by: 1_600) {
                try Task.checkCancellation()
                for (source, file) in files where frame < file.length {
                    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1_600)!
                    try file.read(into: buffer)
                    let data = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
                    await pipeline.append(.init(time: Double(frame) / 16_000, samples: data), source: source)
                }
            }
            let result = try await pipeline.finish(duration: duration)
            events.finish()
            await consumer.value
            return result
        } catch {
            await pipeline.cancel()
            throw error
        }
    }
}
