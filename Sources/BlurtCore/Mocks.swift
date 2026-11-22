import Foundation

// Lightweight fakes so every workstream (especially the app shell) can build and test in isolation.

public final class MockTranscriber: Transcriber {
    public let descriptor = ModelDescriptor(id: "mock-asr", kind: .asr, displayName: "Mock ASR", sizeBytes: 0)
    private let fixed: String
    public init(fixed: String = "um so i think we should uh ship it on friday no wait thursday") { self.fixed = fixed }
    public func prepare(progress: @escaping @Sendable (Double) -> Void) async throws { progress(1) }
    public var isReady: Bool { get async { true } }
    public func transcribe(_ audio: AudioBuffer, options: TranscriptionOptions) async throws -> TranscriptionResult {
        TranscriptionResult(text: fixed, inferenceSeconds: 0.05)
    }
    public func makeStreamingSession(options: TranscriptionOptions) async throws -> (any StreamingTranscriptionSession)? { nil }
}

public final class MockCleaner: TextCleaner {
    public let descriptor = ModelDescriptor(id: "mock-llm", kind: .llm, displayName: "Mock Cleanup", sizeBytes: 0)
    public init() {}
    public func prepare(progress: @escaping @Sendable (Double) -> Void) async throws { progress(1) }
    public var isReady: Bool { get async { true } }
    public func clean(_ request: CleanupRequest) async throws -> CleanupResult {
        CleanupResult(text: request.rawTranscript, inferenceSeconds: 0)
    }
}
