@preconcurrency import AVFoundation
import BlurtAudio
import BlurtCore
@preconcurrency import CoreML
@preconcurrency import FluidAudio

package enum MeetingEcho {
    package static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    package static func distance(_ a: [String], _ b: [String]) -> Int {
        var row = Array(0...b.count)
        for (i, word) in a.enumerated() {
            var next = [i + 1]
            for (j, other) in b.enumerated() {
                next.append(min(row[j + 1] + 1, next[j] + 1, row[j] + (word == other ? 0 : 1)))
            }
            row = next
        }
        return row[b.count]
    }

    package static func isDuplicate(_ mic: TranscriptSegment, of system: TranscriptSegment) -> Bool {
        let overlap = min(mic.end, system.end + 0.35) - max(mic.start, system.start - 0.1)
        let duration = min(mic.end - mic.start, system.end - system.start)
        guard overlap > max(0.15, duration * 0.5) else { return false }
        let a = words(mic.text), b = words(system.text)
        return min(a.count, b.count) >= 3 && Double(distance(a, b)) <= Double(max(a.count, b.count)) * 0.25
    }
}

private struct SpeechRange: Sendable {
    var source: MeetingAudioSource
    var frames: Range<Int>
}

private struct Segmenter {
    var vad = VoiceActivityDetector()
    var remainder: [Float] = []
    var nextFrame = 0
    var firstVoice: Int?
    var lastVoice = 0

    mutating func append(_ samples: [Float], at start: Int) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        if start != nextFrame + remainder.count {
            if let range = flush() { ranges.append(range) }
            nextFrame = start
        }
        remainder.append(contentsOf: samples)
        let frames = remainder.count / 160 * 160
        for i in stride(from: 0, to: frames, by: 160) {
            if vad.process(Array(remainder[i..<(i + 160)])) {
                if firstVoice == nil { firstVoice = nextFrame }
                lastVoice = nextFrame + 160
            }
            nextFrame += 160
            if let firstVoice, nextFrame - firstVoice >= 320_000 || nextFrame - lastVoice >= 9_600 {
                if let range = close() { ranges.append(range) }
            }
        }
        remainder.removeFirst(frames)
        return ranges
    }

    mutating func flush() -> Range<Int>? {
        if !remainder.isEmpty, vad.process(remainder) {
            if firstVoice == nil { firstVoice = nextFrame }
            lastVoice = nextFrame + remainder.count
        }
        remainder.removeAll(keepingCapacity: true)
        vad = .init()
        return close()
    }

    private mutating func close() -> Range<Int>? {
        defer { firstVoice = nil }
        guard let firstVoice, lastVoice - firstVoice >= 1_600 else { return nil }
        return firstVoice..<lastVoice
    }
}

private final class MeetingTrack {
    let url: URL
    private let writer: FileHandle
    private let reader: FileHandle
    var cursor = 0
    var segmenter = Segmenter()
    var lastLevel = -1_100

    init(url: URL) throws {
        self.url = url
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw BlurtError.other("Cannot create a temporary meeting track.")
        }
        writer = try FileHandle(forWritingTo: url)
        reader = try FileHandle(forReadingFrom: url)
    }

    func append(_ samples: [Float], at frame: Int) throws -> [Range<Int>] {
        let skip = max(0, cursor - frame)
        guard skip < samples.count else { return [] }
        while cursor < frame {
            let count = min(frame - cursor, 8192)
            try writer.write(contentsOf: Data(count: count * MemoryLayout<Float>.stride))
            cursor += count
        }
        let start = cursor
        let accepted = Array(samples.dropFirst(skip))
        try accepted.withUnsafeBytes { try writer.write(contentsOf: Data($0)) }
        cursor += accepted.count
        return segmenter.append(accepted, at: start)
    }

    func samples(_ range: Range<Int>) throws -> [Float] {
        let end = min(range.upperBound, cursor)
        guard end > range.lowerBound else { return [] }
        let stride = MemoryLayout<Float>.stride
        try reader.seek(toOffset: UInt64(range.lowerBound * stride))
        let count = end - range.lowerBound
        guard let bytes = try reader.read(upToCount: count * stride), bytes.count == count * stride else {
            throw BlurtError.other("Cannot read the temporary meeting track.")
        }
        var result = [Float](repeating: 0, count: count)
        result.withUnsafeMutableBytes { _ = bytes.copyBytes(to: $0) }
        return result
    }

    func writeCAF(to url: URL) throws {
        let file = try AVAudioFile(forWriting: url, settings: meetingFormat.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: meetingFormat, frameCapacity: 8192)!
        for start in stride(from: 0, to: cursor, by: 8192) {
            try Task.checkCancellation()
            let data = try samples(start..<(start + 8192))
            buffer.frameLength = AVAudioFrameCount(data.count)
            data.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: $0.count) }
            try file.write(from: buffer)
        }
    }
}

actor MeetingPipeline {
    private let transcriber: any Transcriber
    private let options: MeetingCaptureOptions
    private let events: AsyncStream<MeetingEvent>.Continuation
    private let directory: URL
    private let tracks: [MeetingAudioSource: MeetingTrack]
    private var queue: [SpeechRange] = []
    private var worker: Task<Void, Never>?
    private let speakerTracker = LiveSpeakerTracker()
    private var liveSpeakerLabels: Set<String> = []
    private var segments: [TranscriptSegment] = []
    private var heldMic: [TranscriptSegment] = []
    private var publishedSystem: [TranscriptSegment] = []
    private var inFlight: SpeechRange?
    private var recordingError: Error?

    init(transcriber: any Transcriber, options: MeetingCaptureOptions,
         events: AsyncStream<MeetingEvent>.Continuation) throws {
        self.transcriber = transcriber
        self.options = options
        self.events = events
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Blurt-" + UUID().uuidString)
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            tracks = try Dictionary(uniqueKeysWithValues: MeetingAudioSource.allCases.map {
                ($0, try MeetingTrack(url: directory.appendingPathComponent($0.rawValue + ".pcm")))
            })
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    func append(_ chunk: CaptureChunk, source: MeetingAudioSource) {
        guard recordingError == nil, let track = tracks[source] else { return }
        let frame = max(0, Int((chunk.time * 16_000).rounded()))
        if frame - track.lastLevel >= 1_066, !chunk.samples.isEmpty {
            track.lastLevel = frame
            let power = chunk.samples.reduce(Float.zero) { $0 + $1 * $1 } / Float(chunk.samples.count)
            events.yield(.level(source, min(1, (4 * power.squareRoot()).squareRoot())))
        }
        do {
            enqueue(try track.append(chunk.samples, at: frame), source: source)
            if !heldMic.isEmpty { releaseMic() }
        } catch {
            recordingError = error
            events.yield(.warning("Cannot write meeting audio. \(error.localizedDescription)"))
        }
    }

    func flush() {
        for (source, track) in tracks {
            if let range = track.segmenter.flush() { enqueue([range], source: source) }
        }
    }

    private func enqueue(_ ranges: [Range<Int>], source: MeetingAudioSource) {
        guard !ranges.isEmpty else { return }
        queue.append(contentsOf: ranges.map { SpeechRange(source: source, frames: $0) })
        if worker == nil { worker = Task { await drain() } }
    }

    private func drain() async {
        defer { worker = nil }
        while !queue.isEmpty, !Task.isCancelled {
            let speech = queue.removeFirst()
            inFlight = speech
            do {
                let samples = try tracks[speech.source]!.samples(speech.frames)
                let result = try await transcriber.transcribe(.init(samples: samples),
                    options: .init(language: options.language, vocabulary: options.vocabulary))
                try Task.checkCancellation()
                let start = Double(speech.frames.lowerBound) / 16_000
                let end = Double(speech.frames.upperBound) / 16_000
                let speaker: String
                if speech.source == .system {
                    speaker = await speakerTracker.label(samples, start: start, end: end, events: events)
                    liveSpeakerLabels.insert(speaker)
                } else {
                    speaker = "Me"
                }
                try Task.checkCancellation()
                let segment = TranscriptSegment(start: start, end: end, source: speech.source,
                                                speaker: speaker, text: result.text, isFinal: true)
                if !result.text.isEmpty {
                    if speech.source == .microphone && options.captureSystemAudio {
                        heldMic.append(segment)
                    } else {
                        publish(segment)
                    }
                }

            } catch {
                if !Task.isCancelled { events.yield(.warning("Cannot transcribe a meeting segment. \(error.localizedDescription)")) }
            }
            inFlight = nil
            releaseMic()
        }
    }

    private func publish(_ segment: TranscriptSegment) {
        segments.append(segment)
        if segment.source == .system { publishedSystem.append(segment) }
        events.yield(.segment(segment))
    }

    private func releaseMic(force: Bool = false) {
        let system = tracks[.system]!
        let latest = Double(max(system.cursor, tracks[.microphone]!.cursor)) / 16_000
        let ready = heldMic.prefix { mic in
            if force { return true }
            guard mic.end + 0.8 <= latest else { return false }
            let boundary = Int((mic.end + 0.35) * 16_000)
            if let start = system.segmenter.firstVoice, start <= boundary { return false }
            if let inFlight, inFlight.source == .system, inFlight.frames.lowerBound <= boundary { return false }
            return !queue.contains { $0.source == .system && $0.frames.lowerBound <= boundary }
        }
        for mic in ready {
            let recent = publishedSystem.reversed().prefix { $0.end + 0.35 > mic.start }
            if !recent.contains(where: { MeetingEcho.isDuplicate(mic, of: $0) }) { publish(mic) }
        }
        heldMic.removeFirst(ready.count)
    }

    func finish(duration: Double) async throws -> MeetingTranscript {
        flush()
        await worker?.value
        try Task.checkCancellation()
        if let recordingError { throw recordingError }
        releaseMic(force: true)
        if let track = tracks[.system], track.cursor >= 16_000, segments.contains(where: { $0.source == .system }) {
            do {
                let url = directory.appendingPathComponent("system.caf")
                try track.writeCAF(to: url)
                let task = Task.detached {
                    let offline = OfflineDiarizerManager()
                    try await offline.prepareModels(configuration: diarizationComputeConfiguration())
                    return try await offline.process(url).segments
                }
                let spans = try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: {
                    task.cancel()
                }
                try Task.checkCancellation()
                relabel(spans)
            } catch {
                events.yield(.warning("Final speaker identification failed. \(error.localizedDescription)"))
            }
        }
        try Task.checkCancellation()
        let recordedDuration = Double(tracks.values.map(\.cursor).max() ?? 0) / 16_000
        let finalDuration = max(duration, recordedDuration)
        if let url = options.saveAudioTo { try export(to: url, duration: finalDuration) }
        return .init(segments: segments.sorted { ($0.start, $0.end) < ($1.start, $1.end) }, duration: finalDuration)
    }

    private func relabel(_ spans: [TimedSpeakerSegment]) {
        let orderedSpans = spans.sorted { $0.startTimeSeconds < $1.startTimeSeconds }
        var cursor = 0
        var active: [TimedSpeakerSegment] = []
        var assignments: [(Int, String)] = []
        for i in segments.indices where segments[i].source == .system {
            let segment = segments[i]
            while cursor < orderedSpans.count && Double(orderedSpans[cursor].startTimeSeconds) < segment.end {
                active.append(orderedSpans[cursor])
                cursor += 1
            }
            active.removeAll { Double($0.endTimeSeconds) <= segment.start }
            if let id = dominantSpeaker(active, start: segment.start, end: segment.end) {
                assignments.append((i, id))
            }
        }
        var votes: [String: [String: Double]] = [:]
        for (i, id) in assignments {
            let segment = segments[i]
            votes[id, default: [:]][segment.speaker, default: 0] += segment.end - segment.start
        }
        let ranked = votes.flatMap { id, labels in labels.map { (id, $0.key, $0.value) } }
            .sorted { ($0.2, $0.0, $0.1) > ($1.2, $1.0, $1.1) }
        var labels: [String: String] = [:]
        var used: Set<String> = []
        for (id, label, _) in ranked where labels[id] == nil && !used.contains(label) {
            labels[id] = label
            used.insert(label)
        }
        var next = max(1, liveSpeakerLabels.count) + 1
        for (i, id) in assignments {
            if labels[id] == nil {
                labels[id] = "Speaker \(next)"
                next += 1
            }
            if segments[i].speaker != labels[id]! {
                segments[i].speaker = labels[id]!
                events.yield(.segment(segments[i]))
            }
        }
    }

    func cancel() async {
        queue.removeAll()
        worker?.cancel()
        await worker?.value
    }

    private func export(to url: URL, duration: Double) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 2)!
        let isAAC = url.pathExtension.lowercased() == "m4a"
        guard isAAC || url.pathExtension.lowercased() == "caf" else {
            throw BlurtError.other("Meeting audio requires a .caf or .m4a destination.")
        }
        let settings: [String: Any] = isAAC
            ? [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 2]
            : format.settings
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(UUID()).\(url.pathExtension)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
            let file = try AVAudioFile(forWriting: temporary, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192)!
            let end = max(Int(duration * 16_000), tracks.values.map(\.cursor).max() ?? 0)
            for start in stride(from: 0, to: end, by: 8192) {
                try Task.checkCancellation()
                let count = min(8192, end - start)
                buffer.frameLength = AVAudioFrameCount(count)
                for (channel, source) in [MeetingAudioSource.microphone, .system].enumerated() {
                    let data = try tracks[source]!.samples(start..<(start + count))
                    let destination = buffer.floatChannelData![channel]
                    destination.update(repeating: 0, count: count)
                    data.withUnsafeBufferPointer {
                        if let base = $0.baseAddress { destination.update(from: base, count: $0.count) }
                    }
                }
                try file.write(from: buffer)
            }
        }
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: url)
        }
    }
}

private func diarizationComputeConfiguration() -> MLModelConfiguration {
    // Keep Metal available for dictation and avoid GPU graph compilation on the first utterance.
    let configuration = MLModelConfiguration()
    configuration.computeUnits = .cpuAndNeuralEngine
    return configuration
}

private func dominantSpeaker(_ spans: [TimedSpeakerSegment], start: Double, end: Double) -> String? {
    var times: [String: Double] = [:]
    for span in spans {
        let overlap = min(Double(span.endTimeSeconds), end) - max(Double(span.startTimeSeconds), start)
        if overlap > 0 { times[span.speakerId, default: 0] += overlap }
    }
    return times.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key
}

/// Keep synchronous Core ML prediction off the actor that writes live capture to disk.
private actor LiveSpeakerTracker {
    private var diarizer: DiarizerManager?
    private var failed = false
    private var labels: [String: String] = [:]

    func label(_ samples: [Float], start: Double, end: Double,
               events: AsyncStream<MeetingEvent>.Continuation) async -> String {
        guard !failed, !Task.isCancelled else { return "Speaker 1" }
        do {
            if diarizer == nil {
                let models = try await DiarizerModels.downloadIfNeeded(configuration: diarizationComputeConfiguration())
                let manager = DiarizerManager()
                manager.initialize(models: models)
                diarizer = manager
            }
            try Task.checkCancellation()
            let spans = try diarizer!.performCompleteDiarization(samples, atTime: start).segments
            if let id = dominantSpeaker(spans, start: start, end: end) {
                if labels[id] == nil { labels[id] = "Speaker \(labels.count + 1)" }
                return labels[id]!
            }
        } catch {
            if !Task.isCancelled {
                failed = true
                events.yield(.warning("Live speaker identification failed. \(error.localizedDescription)"))
            }
        }
        return "Speaker 1"
    }
}
