import BlurtCore
import Foundation
@preconcurrency import WhisperKit

public actor WhisperKitTranscriber: Transcriber {
    public nonisolated let descriptor = ModelCatalog.whisper
    private static let variant = "openai_whisper-large-v3_turbo_954MB"
    private var engine: WhisperKit?
    private var preparation: Task<Void, Error>?
    private var pending: Task<BlurtCore.TranscriptionResult, Error>?

    public init() {}

    public var isReady: Bool { engine != nil }

    public func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {
        if engine != nil {
            progress(1)
            return
        }
        progress(0)
        if let preparation {
            try await preparation.value
            progress(1)
            return
        }

        let directory = BlurtPaths.model(descriptor.id)
        let task = Task {
            let model = directory.appendingPathComponent("models/argmaxinc/whisperkit-coreml/\(Self.variant)")
            let ready = model.appendingPathComponent(".blurt-prepared")
            let folder: URL
            if FileManager.default.fileExists(atPath: ready.path) {
                folder = model
            } else {
                folder = try await WhisperKit.download(variant: Self.variant, downloadBase: directory) {
                    progress(0.9 * $0.fractionCompleted)
                }
            }
            let engine = try await WhisperKit(.init(
                modelFolder: folder.path, tokenizerFolder: directory, verbose: false, load: true, download: false
            ))
            _ = try await engine.transcribe(
                audioArray: [Float](repeating: 0, count: 16_000),
                decodeOptions: DecodingOptions(language: "en", sampleLength: 4)
            )
            try Data().write(to: folder.appendingPathComponent(".blurt-prepared"), options: .atomic)
            self.engine = engine
        }
        preparation = task
        defer { preparation = nil }
        try await task.value
        progress(1)
    }

    public func transcribe(
        _ audio: AudioBuffer, options: TranscriptionOptions
    ) async throws -> BlurtCore.TranscriptionResult {
        try validateSampleRate(audio)
        guard !audio.samples.isEmpty else { throw BlurtError.noAudio }
        guard engine != nil else { throw BlurtError.modelNotReady(descriptor.id) }
        let previous = pending
        let task = Task {
            _ = await previous?.result
            try Task.checkCancellation()
            return try await decode(audio, options: options)
        }
        pending = task
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func decode(
        _ audio: AudioBuffer, options: TranscriptionOptions
    ) async throws -> BlurtCore.TranscriptionResult {
        guard let engine, let tokenizer = engine.tokenizer else {
            throw BlurtError.modelNotReady(descriptor.id)
        }
        let start = ProcessInfo.processInfo.systemUptime
        let vocabulary = options.vocabulary.joined(separator: ", ").trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = tokenizer.encode(text: " " + vocabulary)
            .filter { $0 < tokenizer.specialTokens.specialTokenBegin }
        let language = languageCode(options.language)
        let decode = DecodingOptions(
            language: language, detectLanguage: language == nil, skipSpecialTokens: true,
            promptTokens: vocabulary.isEmpty ? nil : Array(tokens.prefix(224)), chunkingStrategy: .vad
        )
        let results = try await engine.transcribe(audioArray: audio.samples, decodeOptions: decode)
        return BlurtCore.TranscriptionResult(
            text: results.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }.joined(separator: " "),
            language: results.first?.language,
            inferenceSeconds: ProcessInfo.processInfo.systemUptime - start
        )
    }

    public func makeStreamingSession(options: TranscriptionOptions) async throws -> (any StreamingTranscriptionSession)? {
        nil
    }
}
