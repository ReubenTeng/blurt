import AVFoundation
import BlurtCore
import Foundation

func loadAudio(_ url: URL) throws -> BlurtCore.AudioBuffer {
    let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
    let rate = BlurtCore.AudioBuffer.standardSampleRate
    let frames = Double(file.length) * rate / file.processingFormat.sampleRate
    guard file.length > 0, file.length < Int64(UInt32.max), frames < Double(UInt32.max - 4096),
          let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length)),
          let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
          let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(ceil(frames)) + 4096),
          let converter = AVAudioConverter(from: input.format, to: format) else {
        throw EvalError("Cannot allocate audio buffers for \(url.path)")
    }
    try file.read(into: input)
    let source = ConverterInput(input)
    var error: NSError?
    let status = converter.convert(to: output, error: &error) { _, state in
        source.next(state)
    }
    guard status != .error, error == nil, output.frameLength > 0,
          let channel = output.floatChannelData?[0] else {
        throw EvalError("Cannot convert \(url.path): \(error?.localizedDescription ?? "empty output")")
    }
    return BlurtCore.AudioBuffer(samples: Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength))))
}


// The synchronous converter owns the only callback that reads this buffer.
// The lock protects the one-time handoff to that callback.
private final class ConverterInput: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func next(_ state: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioPCMBuffer? {
        lock.lock()
        defer { lock.unlock() }
        let next = buffer
        buffer = nil
        state.pointee = next == nil ? .endOfStream : .haveData
        return next
    }
}
