import AVFoundation
import BlurtCore
import Foundation

public enum AudioFile {
    public static func read(url: URL) throws -> BlurtCore.AudioBuffer {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        guard let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096),
              let mono = monoBuffer(for: format, capacity: input.frameCapacity),
              let converter = AVAudioConverter(from: mono.format, to: standardFormat()),
              let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: 4096) else {
            throw BlurtError.other("Cannot set up audio file conversion.")
        }
        var samples: [Float] = []
        let source = FileInput(file: file, buffer: input, mono: mono)
        while true {
            var conversionError: NSError?
            let status = converter.convert(to: output, error: &conversionError) { requested, inputStatus in
                source.read(requested, status: inputStatus)
            }
            if let readError = source.error { throw readError }
            if let conversionError { throw conversionError }
            switch status {
            case .haveData, .endOfStream:
                samples.append(contentsOf: samplePointer(output))
            default:
                throw BlurtError.other("Audio file conversion failed.")
            }
            if status == .endOfStream { break }
        }
        return BlurtCore.AudioBuffer(samples: samples)
    }

    /// Write a mono 32-bit float WAV at the buffer's sample rate.
    public static func write(_ audio: BlurtCore.AudioBuffer, to url: URL) throws {
        guard audio.sampleRate.isFinite, audio.sampleRate > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: audio.sampleRate,
                                         channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else {
            throw BlurtError.other("Invalid WAV format.")
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        try audio.samples.withUnsafeBufferPointer { source in
            for offset in stride(from: 0, to: source.count, by: Int(buffer.frameCapacity)) {
                let count = min(Int(buffer.frameCapacity), source.count - offset)
                buffer.frameLength = AVAudioFrameCount(count)
                buffer.floatChannelData![0].update(from: source.baseAddress! + offset, count: count)
                try file.write(from: buffer)
            }
        }
    }
}

func standardFormat() -> AVAudioFormat {
    AVAudioFormat(standardFormatWithSampleRate: BlurtCore.AudioBuffer.standardSampleRate, channels: 1)!
}

func samplePointer(_ buffer: AVAudioPCMBuffer) -> UnsafeBufferPointer<Float> {
    UnsafeBufferPointer(start: buffer.floatChannelData?[0], count: Int(buffer.frameLength))
}

/// AVAudioConverter requests input synchronously during conversion.
private final class FileInput: @unchecked Sendable {
    private let lock = NSLock()
    private let file: AVAudioFile
    private let buffer: AVAudioPCMBuffer
    private let mono: AVAudioPCMBuffer
    private var readError: Error?

    init(file: AVAudioFile, buffer: AVAudioPCMBuffer, mono: AVAudioPCMBuffer) {
        self.file = file
        self.buffer = buffer
        self.mono = mono
    }

    var error: Error? { lock.withLock { readError } }

    func read(_ requested: AVAudioPacketCount,
              status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioPCMBuffer? {
        lock.withLock {
            do {
                if file.framePosition >= file.length {
                    status.pointee = .endOfStream
                    return nil
                }
                try file.read(into: buffer, frameCount: min(requested, buffer.frameCapacity))
                if buffer.frameLength > 0 {
                    status.pointee = .haveData
                    return downmix(buffer, into: mono)
                }
            } catch {
                readError = error
            }
            status.pointee = .endOfStream
            return nil
        }
    }
}

func monoBuffer(for format: AVAudioFormat, capacity: AVAudioFrameCount) -> AVAudioPCMBuffer? {
    guard let mono = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1) else {
        return nil
    }
    return AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: capacity)
}

func downmix(_ input: AVAudioPCMBuffer, into mono: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
    if input.format.channelCount == 1 { return input }
    let channels = Int(input.format.channelCount)
    let frames = Int(input.frameLength)
    let source = input.floatChannelData!
    let destination = mono.floatChannelData![0]
    mono.frameLength = input.frameLength
    if input.format.isInterleaved {
        for frame in 0..<frames {
            var sum: Float = 0
            for channel in 0..<channels {
                sum += source[0][frame * channels + channel]
            }
            destination[frame] = sum / Float(channels)
        }
    } else {
        destination.update(from: source[0], count: frames)
        for channel in 1..<channels {
            for frame in 0..<frames {
                destination[frame] += source[channel][frame]
            }
        }
        for frame in 0..<frames {
            destination[frame] /= Float(channels)
        }
    }
    return mono
}
