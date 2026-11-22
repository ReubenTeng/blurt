import Foundation

public struct TranscriptionOptions: Sendable, Equatable {
    /// BCP-47 language code, or nil for auto-detect.
    public var language: String?
    /// Custom words/phrases to bias recognition toward (names, jargon).
    public var vocabulary: [String]
    public init(language: String? = nil, vocabulary: [String] = []) {
        self.language = language
        self.vocabulary = vocabulary
    }
}

public struct TranscriptionResult: Sendable, Equatable {
    public var text: String
    public var language: String?
    /// Wall-clock seconds spent in inference (for metrics).
    public var inferenceSeconds: TimeInterval
    public init(text: String, language: String? = nil, inferenceSeconds: TimeInterval = 0) {
        self.text = text
        self.language = language
        self.inferenceSeconds = inferenceSeconds
    }
}

/// A speech-to-text engine. Implementations must be safe to call from any task.
public protocol Transcriber: Sendable {
    var descriptor: ModelDescriptor { get }
    /// Download (if needed) and load the model. Reports 0...1 progress. Idempotent.
    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws
    var isReady: Bool { get async }
    /// Full-utterance transcription.
    func transcribe(_ audio: AudioBuffer, options: TranscriptionOptions) async throws -> TranscriptionResult
    /// Optional streaming session: feed chunks while the user speaks so `finish()` is near-instant.
    /// Return nil if unsupported; the pipeline falls back to `transcribe`.
    func makeStreamingSession(options: TranscriptionOptions) async throws -> (any StreamingTranscriptionSession)?
}

public protocol StreamingTranscriptionSession: Sendable {
    func append(_ chunk: AudioBuffer) async throws
    /// Best-effort partial text so far (for live HUD preview).
    func partialText() async -> String
    /// Final transcript of everything appended.
    func finish() async throws -> TranscriptionResult
    func cancel() async
}
