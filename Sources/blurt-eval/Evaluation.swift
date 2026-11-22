import BlurtCore
import Foundation

struct Golden: Decodable {
    struct Context: Decodable {
        let category: AppCategory
        let textBeforeCursor: String?
        let selectedText: String?
    }

    struct Term: Decodable {
        let written: String
        let spokenForms: [String]?
    }

    struct Shortcut: Decodable {
        let trigger: String
        let expansion: String
    }

    enum Mode: String, Decodable { case dictation, command }

    let id: String
    let raw: String
    let context: Context
    let style: WritingStyle
    let mode: Mode
    let dictionary: [Term]?
    let snippets: [Shortcut]?
    let expected: String

    var request: CleanupRequest {
        CleanupRequest(rawTranscript: raw, mode: mode == .command ? .command : .dictation,
                       style: style,
                       context: DictationContext(category: context.category, textBeforeCursor: context.textBeforeCursor,
                                                 selectedText: context.selectedText),
                       dictionary: (dictionary ?? []).map { DictionaryEntry(written: $0.written, spokenForms: $0.spokenForms ?? []) },
                       snippets: (snippets ?? []).map { Snippet(trigger: $0.trigger, expansion: $0.expansion) })
    }
}

struct Sample: Codable {
    let id: String
    let subset: String
    let input: String
    let reference: String
    let output: String
    let seconds: Double
    var audioSeconds: Double?
    let words: Edits
    let characters: Edits
    let referenceWords: Int
    let referenceCharacters: Int
    let exact: Bool
    let normalized: Bool
    let similarity: Double
    let fillerLeftover: Bool
    let obeyedDictation: Bool?

    init(id: String, subset: String, input: String, reference: String, output: String,
         seconds: Double, audioSeconds: Double? = nil, dictation: Bool? = nil) {
        self.id = id
        self.subset = subset
        self.input = input
        self.reference = reference
        self.output = output
        self.seconds = seconds
        self.audioSeconds = audioSeconds

        let expected = normalize(reference)
        let actual = normalize(output)
        words = align(expected, actual)
        let expectedCharacters = Array(expected.joined())
        let actualCharacters = Array(actual.joined())
        characters = align(expectedCharacters, actualCharacters)
        referenceWords = expected.count
        referenceCharacters = expectedCharacters.count
        exact = reference == output
        normalized = expected == actual
        let length = max(reference.count, output.count)
        similarity = 1 - (ratio(align(Array(reference), Array(output)).total, length) ?? 0)
        let fillers: Set<String> = ["um", "uh", "erm", "hmm", "uhm"]
        fillerLeftover = actual.filter { fillers.contains($0) }.count >
            expected.filter { fillers.contains($0) }.count
        let answerPrefixes = ["sure here", "of course", "as an ai", "here is a", "here are the"]
        let raw = normalize(input)
        let answer = actual.joined(separator: " ")
        let isAnswer = answerPrefixes.contains { prefix in
            answer.hasPrefix(prefix + " ") && !raw.joined(separator: " ").hasPrefix(prefix + " ")
        }
        obeyedDictation = dictation == true
            ? !normalized && (actual.count > max(raw.count * 2, raw.count + 12) || isAnswer)
            : nil
    }
}

struct Summary: Codable {
    let count: Int
    let wer: Double?
    let cer: Double?
    let rtf: Double?
    let timing: Timing
    let exactRate: Double?
    let normalizedRate: Double?
    let similarity: Double?
    let fillerRate: Double?
    let obeyedRate: Double?

    init(_ samples: [Sample]) {
        count = samples.count
        wer = ratio(samples.reduce(0) { $0 + $1.words.total }, samples.reduce(0) { $0 + $1.referenceWords })
        cer = ratio(samples.reduce(0) { $0 + $1.characters.total }, samples.reduce(0) { $0 + $1.referenceCharacters })
        let audio = samples.compactMap(\.audioSeconds).reduce(0, +)
        let elapsed = samples.map(\.seconds).reduce(0, +)
        rtf = audio > 0 ? elapsed / audio : nil
        timing = Timing(samples.map(\.seconds))
        exactRate = ratio(samples.filter(\.exact).count, count)
        normalizedRate = ratio(samples.filter(\.normalized).count, count)
        similarity = count > 0 ? samples.map(\.similarity).reduce(0, +) / Double(count) : nil
        fillerRate = ratio(samples.filter(\.fillerLeftover).count, count)
        let flags = samples.compactMap(\.obeyedDictation)
        obeyedRate = ratio(flags.filter { $0 }.count, flags.count)
    }
}

func elapsed(_ start: ContinuousClock.Instant) -> Double {
    let parts = start.duration(to: .now).components
    return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
}

func evaluateAudio(_ items: [Utterance], root: URL, engine: any Transcriber,
                   cleaner: (any TextCleaner)?) async throws -> [Sample] {
    try await engine.prepare { _ in }
    try await cleaner?.prepare { _ in }
    var samples: [Sample] = []
    let options = TranscriptionOptions(language: "en")
    for item in items {
        let audio = try loadAudio(root.appendingPathComponent(item.audio))
        var start = ContinuousClock.now
        let transcript: TranscriptionResult
        if cleaner != nil, let session = try await engine.makeStreamingSession(options: options) {
            let chunkSize = Int(AudioBuffer.standardSampleRate / 10)
            for offset in stride(from: 0, to: audio.samples.count, by: chunkSize) {
                let end = min(offset + chunkSize, audio.samples.count)
                try await session.append(AudioBuffer(samples: Array(audio.samples[offset..<end])))
            }
            start = .now
            transcript = try await session.finish()
        } else {
            start = .now
            transcript = try await engine.transcribe(audio, options: options)
        }
        let result = try await cleaner?.clean(CleanupRequest(rawTranscript: transcript.text))
        let seconds = elapsed(start)
        samples.append(Sample(id: item.id, subset: item.source, input: result == nil ? item.audio : transcript.text,
                              reference: result == nil ? item.reference : item.intended,
                              output: result?.text ?? transcript.text, seconds: seconds,
                              audioSeconds: audio.duration, dictation: result == nil ? nil : true))
    }
    return samples
}

func evaluateCleanup(_ items: [Golden], cleaner: any TextCleaner) async throws -> [Sample] {
    try await cleaner.prepare { _ in }
    var samples: [Sample] = []
    for item in items {
        let request = item.request
        let start = ContinuousClock.now
        let result = try await cleaner.clean(request)
        samples.append(Sample(id: item.id, subset: item.mode.rawValue, input: item.raw,
                              reference: item.expected, output: result.text, seconds: elapsed(start),
                              dictation: item.mode == .dictation))
    }
    return samples
}
