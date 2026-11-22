import AVFoundation
import BlurtAudio
import BlurtCore
import Foundation

func audioTests() -> [TestCase] {
    [
        TestCase(name: "audio.vad.noise.speech.hangover") {
            var vad = VoiceActivityDetector()
            var random: UInt32 = 42
            for _ in 0..<40 {
                let noise = (0..<160).map { _ in
                    random = random &* 1_664_525 &+ 1_013_904_223
                    return (Float(random) / Float(UInt32.max) * 2 - 1) * 0.017
                }
                try expect(!vad.process(noise))
            }
            let speech = tone(count: 160, rate: 16_000)
            try expect(vad.process(speech))
            try expect(!vad.isActive)
            try expect(vad.process(speech))
            try expect(vad.isActive)
            let silence = [Float](repeating: 0, count: 160)
            for _ in 0..<19 {
                try expect(!vad.process(silence))
                try expect(vad.isActive)
            }
            vad.process(silence)
            try expect(!vad.isActive)
        },
        TestCase(name: "audio.trim.padding.and.silence") {
            var utterance = Utterance()
            let silence = [Float](repeating: 0, count: 4_800)
            let speech = tone(count: 1_600, rate: 16_000)
            let samples = silence + speech + silence
            samples.withUnsafeBufferPointer { input in
                utterance.append(.init(rebasing: input[..<533])) { _ in }
                utterance.append(.init(rebasing: input[533...])) { _ in }
            }
            let padding = [Float](repeating: 0, count: 2_400)
            try expectEqual(utterance.finish().samples, padding + speech + padding)

            var quiet = Utterance()
            silence.withUnsafeBufferPointer { quiet.append($0) { _ in } }
            try expectEqual(quiet.finish(), .empty)
        },
        TestCase(name: "audio.wav.float.roundtrip") {
            let url = temporaryWAV()
            defer { try? FileManager.default.removeItem(at: url) }
            let original = BlurtCore.AudioBuffer(samples: tone(count: 7_123, rate: 16_000))
            try AudioFile.write(original, to: url)
            try expectEqual(AudioFile.read(url: url), original)
        },
        TestCase(name: "audio.wav.pcm16.stereo.resample") {
            let url = temporaryWAV()
            defer { try? FileManager.default.removeItem(at: url) }
            let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000,
                                       channels: 2, interleaved: true)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24_000)!
            buffer.frameLength = 24_000
            let samples = tone(count: 24_000, rate: 48_000)
            let pcm = buffer.int16ChannelData![0]
            for (index, sample) in samples.enumerated() {
                pcm[index * 2] = 0
                pcm[index * 2 + 1] = Int16(sample * 32_767)
            }
            do {
                let file = try AVAudioFile(forWriting: url, settings: format.settings,
                                           commonFormat: .pcmFormatInt16, interleaved: true)
                try file.write(from: buffer)
            }
            let result = try AudioFile.read(url: url)
            try expectEqual(result.sampleRate, 16_000)
            try expect(abs(result.samples.count - 8_000) <= 1, "Got \(result.samples.count) samples.")
            let middle = result.samples[1_000..<7_000]
            let crossings = zip(middle, middle.dropFirst()).filter { $0 <= 0 && $1 > 0 }.count
            try expect(abs(crossings - 150) <= 1)
            try expect((middle.max() ?? 0) > 0.04, "The right channel must contribute to the mono signal.")
        },
    ]
}

private func tone(count: Int, rate: Double) -> [Float] {
    (0..<count).map { 0.2 * Float(sin(2 * .pi * 400 * Double($0) / rate)) }
}

private func temporaryWAV() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
}
