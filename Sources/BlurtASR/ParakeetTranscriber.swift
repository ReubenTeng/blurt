@preconcurrency import AVFoundation
import BlurtCore
import FluidAudio
import Foundation

public actor ParakeetTranscriber: Transcriber {
    public nonisolated let descriptor = ModelCatalog.parakeet
    private var models: AsrModels?
    private var preparation: Task<Void, Error>?
    private var vocabularyModels: Task<CtcModels, Error>?

    public init() {
        // FluidAudio logs partial transcripts and vocabulary terms at debug level.
        AppLogger.minimumLevel = max(AppLogger.minimumLevel, .warning)
    }

    public var isReady: Bool { models != nil }

    public func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {
        if models != nil {
            progress(1)
            return
        }
        progress(0)
        if let preparation {
            try await preparation.value
            progress(1)
            return
        }

        let directory = BlurtPaths.model(descriptor.id).appendingPathComponent(Repo.parakeetV3.folderName, isDirectory: true)
        let task = Task {
            let models = try await AsrModels.downloadAndLoad(to: directory, version: .v3) {
                progress(0.95 * $0.fractionCompleted)
            }
            let manager = AsrManager(models: models)
            var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
            _ = try await manager.transcribe([Float](repeating: 0, count: 16_000), decoderState: &state)
            self.models = models
        }
        preparation = task
        defer { preparation = nil }
        try await task.value
        progress(1)
    }

    public func transcribe(_ audio: BlurtCore.AudioBuffer, options: TranscriptionOptions) async throws -> TranscriptionResult {
        try validateSampleRate(audio)
        guard !audio.samples.isEmpty else { throw BlurtError.noAudio }
        guard let models else { throw BlurtError.modelNotReady(descriptor.id) }
        let booster: VocabularyBoostingSession?
        if let vocabulary = vocabularyContext(options.vocabulary) {
            booster = try await VocabularyBoostingSession(
                vocabulary: vocabulary, ctcModels: loadVocabularyModels()
            )
        } else {
            booster = nil
        }
        let start = ProcessInfo.processInfo.systemUptime
        let language = languageCode(options.language).flatMap(Language.init(rawValue:))
        let manager = AsrManager(models: models)
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result = try await manager.transcribe(audio.samples, decoderState: &state, language: language)
        var text = result.text
        if let booster {
            let rescored = await booster.rescore(
                text: result.text, tokenTimings: result.tokenTimings ?? [], audioSamples: audio.samples
            )
            text = rescored?.text ?? text
        }
        return TranscriptionResult(text: text, inferenceSeconds: ProcessInfo.processInfo.systemUptime - start)
    }

    public func makeStreamingSession(options: TranscriptionOptions) async throws -> (any StreamingTranscriptionSession)? {
        guard let models else { throw BlurtError.modelNotReady(descriptor.id) }
        let language = languageCode(options.language).flatMap(Language.init(rawValue:))
        let manager = SlidingWindowAsrManager(config: .init(
            chunkSeconds: 6, hypothesisChunkSeconds: 1, leftContextSeconds: 2,
            rightContextSeconds: 2, minContextForConfirmation: 6, language: language
        ))
        try await manager.loadModels(models)
        if let vocabulary = vocabularyContext(options.vocabulary) {
            try await manager.configureVocabularyBoosting(
                vocabulary: vocabulary, ctcModels: loadVocabularyModels()
            )
        }
        try await manager.startStreaming()
        return ParakeetSession(manager: manager)
    }

    private func vocabularyContext(_ words: [String]) -> CustomVocabularyContext? {
        let terms = words.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { CustomVocabularyTerm(text: $0) }
        return terms.isEmpty ? nil : CustomVocabularyContext(terms: terms)
    }

    private func loadVocabularyModels() async throws -> CtcModels {
        if let vocabularyModels { return try await vocabularyModels.value }
        let directory = BlurtPaths.model(descriptor.id).appendingPathComponent(Repo.parakeetCtc110m.folderName, isDirectory: true)
        let task = Task { try await CtcModels.downloadAndLoad(to: directory) }
        vocabularyModels = task
        do { return try await task.value }
        catch {
            vocabularyModels = nil
            throw error
        }
    }
}

private actor ParakeetSession: StreamingTranscriptionSession {
    private let manager: SlidingWindowAsrManager
    private var hasAudio = false
    private var cancelled = false
    private var final: Task<TranscriptionResult, Error>?

    init(manager: SlidingWindowAsrManager) { self.manager = manager }

    deinit {
        guard !cancelled, final == nil else { return }
        let manager = manager
        Task { await manager.cancel() }
    }

    func append(_ chunk: BlurtCore.AudioBuffer) async throws {
        guard !cancelled else { throw CancellationError() }
        guard final == nil else { throw BlurtError.other("Speech session has ended.") }
        try validateSampleRate(chunk)
        guard !chunk.samples.isEmpty else { return }
        guard let count = AVAudioFrameCount(exactly: chunk.samples.count),
              let format = AVAudioFormat(standardFormatWithSampleRate: chunk.sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
              let channel = buffer.floatChannelData?[0] else {
            throw BlurtError.other("Cannot allocate speech audio buffer.")
        }
        buffer.frameLength = count
        chunk.samples.withUnsafeBufferPointer { samples in
            if let base = samples.baseAddress { channel.update(from: base, count: samples.count) }
        }
        hasAudio = true
        await manager.streamAudio(buffer)
    }

    func partialText() async -> String {
        guard !cancelled else { return "" }
        if let final { return (try? await final.value.text) ?? "" }
        let confirmed = await manager.confirmedTranscript
        let volatile = await manager.volatileTranscript
        return [confirmed, volatile].filter { !$0.isEmpty }.joined(separator: " ")
    }

    func cancel() async {
        guard !cancelled else { return }
        cancelled = true
        final?.cancel()
        await manager.cancel()
    }

    func finish() async throws -> TranscriptionResult {
        guard !cancelled else { throw CancellationError() }
        if let final { return try await final.value }
        guard hasAudio else { throw BlurtError.noAudio }
        let task = Task { [manager] in
            let start = ProcessInfo.processInfo.systemUptime
            let text = try await manager.finish()
            try Task.checkCancellation()
            return TranscriptionResult(text: text, inferenceSeconds: ProcessInfo.processInfo.systemUptime - start)
        }
        final = task
        return try await task.value
    }
}
