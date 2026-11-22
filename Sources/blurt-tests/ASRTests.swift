import AVFoundation
import BlurtASR
import BlurtCore
import Foundation

func asrTests() -> [TestCase] {
    var tests = [
        TestCase(name: "asr catalog creates both engines") {
            try expectEqual(ModelCatalog.descriptors.count, 2)
            for descriptor in ModelCatalog.descriptors {
                let engine = try ModelCatalog.makeTranscriber(id: descriptor.id)
                try expectEqual(engine.descriptor, descriptor)
                let ready = await engine.isReady
                try expect(!ready)
                do {
                    _ = try await engine.transcribe(BlurtCore.AudioBuffer(samples: [0]), options: .init())
                    throw TestFailure(description: "Unprepared engine accepted audio")
                } catch let error as BlurtError {
                    try expectEqual(error, .modelNotReady(descriptor.id))
                }
            }
        }
    ]
    if ProcessInfo.processInfo.environment["BLURT_ASR_SMOKE"] == "1" {
        tests.append(TestCase(name: "asr Parakeet smoke") {
            try await parakeetSmoke()
        })
    }
    if ProcessInfo.processInfo.environment["BLURT_WHISPER_SMOKE"] == "1" {
        tests.append(TestCase(name: "asr WhisperKit smoke") {
            let engine = WhisperKitTranscriber()
            let audio = try synthesize(smokeText)
            try await engine.prepare { _ in }
            let result = try await engine.transcribe(audio, options: .init(language: "en-US", vocabulary: ["project schedule"]))
            let wer = wordErrorRate(expected: smokeText, actual: result.text)
            print(String(format: "WhisperKit batch %.3f s and %.1f%% WER", result.inferenceSeconds, wer * 100))
            print(result.text)
            try expect(wer <= 0.10)
            try expectEqual(result.language, "en")
        })
    }
    return tests
}

private let smokeText = "Please send the revised project schedule to the design team before lunch. We can review the changes together tomorrow morning and decide which tasks we should finish first."

private func parakeetSmoke() async throws {
    let expected = smokeText
    let audio = try synthesize(expected)
    let engine = ParakeetTranscriber()
    let start = ProcessInfo.processInfo.systemUptime
    try await engine.prepare { _ in }
    let preparation = ProcessInfo.processInfo.systemUptime - start
    let batch = try await engine.transcribe(audio, options: .init(language: "en"))
    let batchWER = wordErrorRate(expected: expected, actual: batch.text)

    guard let session = try await engine.makeStreamingSession(options: .init(language: "en")) else {
        throw TestFailure(description: "Parakeet streaming session unavailable")
    }
    let pace = ContinuousClock.now
    for offset in stride(from: 0, to: audio.samples.count, by: 1600) {
        let end = min(offset + 1600, audio.samples.count)
        try await session.append(BlurtCore.AudioBuffer(samples: Array(audio.samples[offset..<end])))
        try await Task.sleep(until: pace + .seconds(Double(end) / audio.sampleRate), clock: .continuous)
    }
    let release = ProcessInfo.processInfo.systemUptime
    let streamed = try await session.finish()
    let finish = ProcessInfo.processInfo.systemUptime - release
    let streamWER = wordErrorRate(expected: expected, actual: streamed.text)

    print(String(format: "Parakeet audio %.2f s, prepare %.2f s, batch %.3f s and %.1f%% WER, finish %.3f s and %.1f%% WER",
                 audio.duration, preparation, batch.inferenceSeconds, batchWER * 100, finish, streamWER * 100))
    print("Batch: \(batch.text)\nStreamed: \(streamed.text)")
    try expect(batchWER <= 0.10)
    try expect(streamWER <= 0.10)

    let biased = try await engine.transcribe(audio, options: .init(language: "en", vocabulary: ["project schedule"]))
    try expect(wordErrorRate(expected: expected, actual: biased.text) <= 0.10)
}

private func synthesize(_ text: String) throws -> BlurtCore.AudioBuffer {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).caf")
    defer { try? FileManager.default.removeItem(at: url) }
    // AIFF cannot store the little-endian Float32 format requested from say.
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    process.arguments = ["-o", url.path, "--data-format=LEF32@16000", "-r", "130", text]
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw TestFailure(description: "say failed") }
    let file = try AVAudioFile(forReading: url)
    guard let frames = AVAudioFrameCount(exactly: file.length),
          let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames),
          file.processingFormat.channelCount == 1 else {
        throw TestFailure(description: "Unexpected speech audio format")
    }
    try file.read(into: buffer)
    guard let channel = buffer.floatChannelData?[0] else {
        throw TestFailure(description: "Expected Float32 speech audio")
    }
    return BlurtCore.AudioBuffer(
        samples: Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))),
        sampleRate: file.processingFormat.sampleRate
    )
}

private func wordErrorRate(expected: String, actual: String) -> Double {
    func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
    let reference = words(expected)
    let hypothesis = words(actual)
    var previous = Array(0...hypothesis.count)
    for (row, expectedWord) in reference.enumerated() {
        var current = [row + 1]
        for (column, actualWord) in hypothesis.enumerated() {
            let substitution = previous[column] + (expectedWord == actualWord ? 0 : 1)
            current.append(min(substitution, current[column] + 1, previous[column + 1] + 1))
        }
        previous = current
    }
    return Double(previous[hypothesis.count]) / Double(reference.count)
}
