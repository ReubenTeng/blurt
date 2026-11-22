import AppKit
@preconcurrency import AVFoundation
import AudioToolbox
import BlurtAudio
import BlurtCore
import CoreAudio
import os

struct AudioProcess {
    var id: AudioObjectID
    var pid: pid_t
    var bundleID: String
    var usesInput: Bool

    static let hardware = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    static func value<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) -> T {
        var result = initial
        var size = UInt32(MemoryLayout<T>.size)
        var property = address(selector)
        _ = withUnsafeMutableBytes(of: &result) {
            AudioObjectGetPropertyData(id, &property, 0, nil, &size, $0.baseAddress!)
        }
        return result
    }

    static func current() -> [Self] {
        var property = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(hardware, &property, 0, nil, &size) == noErr, size > 0 else { return [] }
        let stride = MemoryLayout<AudioObjectID>.stride
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / stride)
        guard ids.withUnsafeMutableBytes({
            AudioObjectGetPropertyData(hardware, &property, 0, nil, &size, $0.baseAddress!)
        }) == noErr else { return [] }
        return ids.prefix(Int(size) / stride).map { id in
            let bundle = value(id, kAudioProcessPropertyBundleID, Optional<Unmanaged<CFString>>.none)
            return Self(id: id, pid: value(id, kAudioProcessPropertyPID, pid_t(0)),
                        bundleID: bundle?.takeRetainedValue() as String? ?? "",
                        usesInput: value(id, kAudioProcessPropertyIsRunningInput, UInt32(0)) != 0)
        }
    }

    func matches(_ bundle: String) -> Bool {
        bundleID.caseInsensitiveCompare(bundle) == .orderedSame
            || bundleID.lowercased().hasPrefix(bundle.lowercased() + ".")
    }
}

struct CaptureChunk: Sendable {
    let time: Double
    let samples: [Float]
}

let meetingFormat = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!

// One converter per callback stream. The lock also protects converter input during synchronous conversion.
private final class CaptureConverter: @unchecked Sendable {
    private let lock = NSLock()
    private let converter: AVAudioConverter
    private var nextTime: Double?
    private let output = AVAudioPCMBuffer(pcmFormat: meetingFormat, frameCapacity: 8192)!

    init?(_ format: AVAudioFormat) {
        guard let converter = AVAudioConverter(from: format, to: meetingFormat) else { return nil }
        self.converter = converter
        converter.downmix = true
        converter.primeMethod = .none
    }

    func receive(_ buffer: AVAudioPCMBuffer, at time: Double, emit: (CaptureChunk) -> Void) {
        lock.withLock {
            let input = ConverterInput(buffer)
            var timestamp = nextTime.flatMap { abs($0 - time) < 0.08 ? $0 : nil } ?? time
            repeat {
                var error: NSError?
                let status = converter.convert(to: output, error: &error) { _, state in input.take(state) }
                guard status == .haveData || status == .inputRanDry, output.frameLength > 0,
                      let samples = output.floatChannelData?[0] else { break }
                emit(.init(time: timestamp, samples: Array(UnsafeBufferPointer(start: samples, count: Int(output.frameLength)))))
                timestamp += Double(output.frameLength) / 16_000
                if status == .inputRanDry { break }
            } while true
            nextTime = timestamp
        }
    }
}

// AVAudioConverter invokes the input callback synchronously.
private final class ConverterInput: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?
    init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }

    func take(_ state: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioPCMBuffer? {
        defer { buffer = nil }
        state.pointee = buffer == nil ? .noDataNow : .haveData
        return buffer
    }
}

private func captureTime(_ hostTime: UInt64) -> Double {
    hostTime == 0 ? ProcessInfo.processInfo.systemUptime : AVAudioTime.seconds(forHostTime: hostTime)
}

public enum SystemAudioPermission {
    public enum Status: Sendable { case unknown, captureStarted }

    /// Core Audio requests access when the IO starts. macOS exposes no public authorization-status query.
    public static func preflight() -> Status { .unknown }

    /// Start a short private tap to trigger the system prompt, if necessary.
    public static func request() async throws -> Status {
        try await Task.detached {
            let capture = try SystemAudioCapture(processBundleIDs: nil) { _ in }
            withExtendedLifetime(capture) {}
            return .captureStarted
        }.value
    }
}

/// Captures local process output as 16 kHz mono Float32 with host-clock timestamps.
public final class SystemAudioCapture {
    private struct State {
        var tap: ProcessTap?
        var selection: [AudioObjectID]
        var stopped = false
    }

    private let state: OSAllocatedUnfairLock<State>
    private let timer: DispatchSourceTimer

    public convenience init(processBundleIDs: [String]? = nil,
                            onWarning: @escaping @Sendable (String) -> Void = { _ in },
                            onSamples: @escaping @Sendable ([Float], TimeInterval) -> Void) throws {
        try self.init(processBundleIDs: processBundleIDs, warn: onWarning) { onSamples($0.samples, $0.time) }
    }

    init(processBundleIDs: [String]?, warn: @escaping @Sendable (String) -> Void = { _ in },
         emit: @escaping @Sendable (CaptureChunk) -> Void) throws {
        let selection = Self.selection(processBundleIDs)
        let global = processBundleIDs == nil
        let tap = global || !selection.isEmpty ? try ProcessTap(selection: selection, global: global, emit: emit) : nil
        let state = OSAllocatedUnfairLock(uncheckedState: State(tap: tap, selection: selection))
        self.state = state
        timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "Blurt.SystemAudio.Processes"))
        timer.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1))
        timer.setEventHandler {
            let selection = Self.selection(processBundleIDs)
            let error: Error? = state.withLockUnchecked { state in
                guard !state.stopped, state.selection != selection else { return nil }
                state.selection = selection
                state.tap = nil
                guard global || !selection.isEmpty else { return nil }
                do {
                    state.tap = try ProcessTap(selection: selection, global: global, emit: emit)
                    return nil
                } catch {
                    return error
                }
            }
            if let error { warn("System audio is unavailable. \(error.localizedDescription)") }
        }
        timer.resume()
    }

    public func stop() {
        timer.cancel()
        state.withLockUnchecked {
            $0.stopped = true
            $0.tap = nil
        }
    }

    deinit { stop() }

    private static func selection(_ bundles: [String]?) -> [AudioObjectID] {
        AudioProcess.current().filter { process in
            if let bundles {
                return process.pid != getpid() && bundles.contains(where: process.matches)
            }
            return process.pid == getpid()
        }.map(\.id).sorted()
    }
}

/// Each instance owns a private tap and its private aggregate device.
private final class ProcessTap {
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var io: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "Blurt.SystemAudio")

    init(selection: [AudioObjectID], global: Bool, emit: @escaping @Sendable (CaptureChunk) -> Void) throws {
        do {
            let description = global ? CATapDescription(monoGlobalTapButExcludeProcesses: selection)
                : CATapDescription(monoMixdownOfProcesses: selection)
            description.isPrivate = true
            try check(AudioHardwareCreateProcessTap(description, &tap))
            var empty = AudioStreamBasicDescription()
            var property = AudioProcess.address(kAudioTapPropertyFormat)
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try check(AudioObjectGetPropertyData(tap, &property, 0, nil, &size, &empty))
            guard let format = AVAudioFormat(streamDescription: &empty),
                  let conversion = CaptureConverter(format) else { throw BlurtError.noAudio }

            let settings: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Blurt System Audio",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true,
                ]],
            ]
            try check(AudioHardwareCreateAggregateDevice(settings as CFDictionary, &device))
            try check(AudioDeviceCreateIOProcIDWithBlock(&io, device, queue) { _, data, time, _, _ in
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: data) else { return }
                conversion.receive(buffer, at: captureTime(time.pointee.mHostTime), emit: emit)
            })
            try check(AudioDeviceStart(device, io))
        } catch {
            stop()
            throw error
        }
    }

    private func stop() {
        if let io {
            AudioDeviceStop(device, io)
            AudioDeviceDestroyIOProcID(device, io)
            self.io = nil
        }
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device); device = kAudioObjectUnknown }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap); tap = kAudioObjectUnknown }
    }

    deinit { stop() }

    private func check(_ status: OSStatus) throws {
        guard status == noErr else { throw BlurtError.other("System audio capture failed (Core Audio error \(status)).") }
    }
}

final class MeetingMicrophone {
    private let engine = AVAudioEngine()

    init(deviceUID: String?, emit: @escaping @Sendable (CaptureChunk) -> Void) throws {
        let input = engine.inputNode
        if let deviceUID {
            var device = AudioDeviceID(kAudioObjectUnknown)
            var translation = AudioProcess.address(kAudioHardwarePropertyTranslateUIDToDevice)
            var size = UInt32(MemoryLayout<AudioDeviceID>.size)
            var uid: CFString = deviceUID as CFString
            let lookup = withUnsafeBytes(of: &uid) { bytes in
                AudioObjectGetPropertyData(AudioProcess.hardware, &translation,
                                           UInt32(bytes.count), bytes.baseAddress, &size, &device)
            }
            guard lookup == noErr,
                  device != kAudioObjectUnknown, let unit = input.audioUnit,
                  AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                       kAudioUnitScope_Global, 0, &device, size) == noErr else {
                throw BlurtError.other("Cannot select the meeting microphone.")
            }
        }
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0,
              let conversion = CaptureConverter(format) else { throw BlurtError.noAudio }
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate / 30), format: nil) { buffer, time in
            conversion.receive(buffer, at: captureTime(time.hostTime), emit: emit)
        }
        engine.prepare()
        try engine.start()
    }

    deinit { engine.stop() }
}
