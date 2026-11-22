import AVFoundation
import BlurtASR
import BlurtAudio
import BlurtCore
import BlurtMeetings
import Foundation
import os

func meetingTests() -> [TestCase] {
    [
        TestCase(name: "meeting echo requires similar words and overlapping time") {
            let system = TranscriptSegment(start: 1, end: 4, source: .system, speaker: "Speaker 1",
                                           text: "Please send the final report.", isFinal: true)
            var mic = TranscriptSegment(start: 1.2, end: 4.2, source: .microphone, speaker: "Me",
                                        text: "Please send final report!", isFinal: true)
            try expect(MeetingEcho.isDuplicate(mic, of: system))
            mic.start += 5
            mic.end += 5
            try expect(!MeetingEcho.isDuplicate(mic, of: system))
            mic.start = 1.2
            mic.end = 4.2
            mic.text = "I will send it tomorrow"
            try expect(!MeetingEcho.isDuplicate(mic, of: system))
        },
        TestCase(name: "meeting detector debounces a fake microphone source") {
            let fake = OSAllocatedUnfairLock(initialState: ["zoom": "Zoom"])
            let source: @Sendable () -> [String: String] = { fake.withLock { $0 } }
            var state = MeetingDebounce()
            try expectEqual(state.update(source()), [])
            try expectEqual(state.update(source()), [.started(appName: "Zoom", bundleID: "zoom")])
            fake.withLock { $0 = [:] }
            try expectEqual(state.update(source()), [])
            fake.withLock { $0 = ["zoom": "Zoom"] }
            try expectEqual(state.update(source()), [])
            fake.withLock { $0 = [:] }
            try expectEqual(state.update(source()), [])
            try expectEqual(state.update(source()), [])
            try expectEqual(state.update(source()), [.ended(bundleID: "zoom")])
            try expectEqual(state.update(source()), [])
        },
        TestCase(name: "meeting two-speaker file smoke") {
            guard ProcessInfo.processInfo.environment["BLURT_MEETING_SMOKE"] == "1" else { return }
            try await meetingSmoke()
        },
    ]
}

private func meetingSmoke() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let lines = [
        "We can finish the design by Friday and ask the team to review it.",
        "I will check the schedule and send a revised estimate tomorrow morning.",
        "Please add the test results to the report before the next meeting.",
        "The client asked for a short summary and a list of the remaining issues.",
    ]
    var system = [Float](repeating: 0, count: 8_000)
    var spans: [Range<Double>] = []
    for (i, line) in lines.enumerated() {
        let file = directory.appendingPathComponent("voice-\(i).aiff")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", i.isMultiple(of: 2) ? "Daniel" : "Samantha", "-o", file.path, line]
        try say.run()
        say.waitUntilExit()
        try expectEqual(say.terminationStatus, 0)
        let start = Double(system.count) / 16_000
        system += try AudioFile.read(url: file).samples
        spans.append(start..<(Double(system.count) / 16_000))
        system += [Float](repeating: 0, count: 16_000)
    }
    let mic = system.enumerated().map { i, _ -> Float in
        let original = i - 3_200
        guard original >= 0, spans[0].contains(Double(original) / 16_000) else { return 0 }
        return system[original] * 0.55
    }
    let micURL = directory.appendingPathComponent("mic.wav")
    let systemURL = directory.appendingPathComponent("system.wav")
    let exportURL = directory.appendingPathComponent("recording.m4a")
    try AudioFile.write(.init(samples: mic), to: micURL)
    try AudioFile.write(.init(samples: system), to: systemURL)
    let transcriber = ParakeetTranscriber()
    let baseline = try await LiveMeetingSession.transcribeFiles(microphone: micURL, system: systemURL,
                                                                transcriber: transcriber, options: .init(captureSystemAudio: false))
    let transcript = try await LiveMeetingSession.transcribeFiles(microphone: micURL, system: systemURL,
                                                                  transcriber: transcriber,
                                                                  options: .init(saveAudioTo: exportURL)) { event in
        if case let .warning(message) = event { print(message) }
    }
    let remote = transcript.segments.filter { $0.source == .system }
    let reference = MeetingEcho.words(lines.joined(separator: " "))
    let hypothesis = MeetingEcho.words(remote.map(\.text).joined(separator: " "))
    let wer = Double(MeetingEcho.distance(reference, hypothesis)) / Double(reference.count)
    let labels = Array(Set(remote.map(\.speaker))).sorted()
    var scores: [(Double, Double)] = []
    for first in labels {
        for second in labels where first != second {
            var correct = 0.0
            var total = 0.0
            for segment in remote {
                for (i, span) in spans.enumerated() {
                    let overlap = max(0, min(segment.end, span.upperBound) - max(segment.start, span.lowerBound))
                    total += overlap
                    if segment.speaker == (i.isMultiple(of: 2) ? first : second) { correct += overlap }
                }
            }
            scores.append((correct, total))
        }
    }
    let accuracy = scores.map { $0.1 > 0 ? $0.0 / $0.1 : 0 }.max() ?? 0
    let remainingEchoes = transcript.segments.filter { $0.source == .microphone }.count
    print("Meeting smoke: WER \(wer), speaker accuracy \(accuracy), echo segments \(baseline.segments.count) → \(remainingEchoes)")
    try expect(wer < 0.30)
    try expect(accuracy >= 0.75)
    try expect(!baseline.segments.isEmpty)
    try expectEqual(remainingEchoes, 0)
    let export = try AVAudioFile(forReading: exportURL)
    try expectEqual(export.processingFormat.channelCount, 2)
    try expect(abs(Double(export.length) / export.processingFormat.sampleRate - transcript.duration) < 0.15)
}
