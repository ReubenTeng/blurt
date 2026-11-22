import BlurtCore
import Combine
import Foundation

@MainActor
enum AppLogicTests {
    struct Failure: Error { let message: String }

    static func run() async -> Bool {
        do {
            try await exercise()
            print("Blurt self-test passed")
            return true
        } catch let error as Failure {
            print("Blurt self-test failed: \(error.message)")
        } catch {
            print("Blurt self-test failed: \(error)")
        }
        return false
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure(message: message) }
    }

    private static func exercise() async throws {
        let suite = "BlurtTests.\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else { throw Failure(message: "Open test defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = folder.appendingPathComponent("history.sqlite")
        let history = HistoryStore(url: database)
        let settings = SettingsStore(defaults: defaults)
        settings.preferences.settings.playSounds = false
        settings.preferences.settings.styles[.email] = .casual
        settings.preferences.dictionary = [DictionaryEntry(written: "Blurt", spokenForms: ["blurt"])]
        settings.preferences.snippets = [Snippet(trigger: "sign off", expansion: "Thanks")]
        let restored = SettingsStore(defaults: defaults).preferences
        try expect(restored.settings == settings.preferences.settings
                   && restored.dictionary == settings.preferences.dictionary
                   && restored.snippets == settings.preferences.snippets, "Settings round trip")

        var env = AppEnvironment.mock
        let asr = TestASR()
        let cleaner = TestCleaner()
        let inserter = TestInserter()
        env.context = TestContext()
        env.transcriber = asr
        env.cleaner = cleaner
        env.inserter = inserter
        var clipboard = ""
        var target = DictationController.InsertionTarget(pid: 123, bundleID: "test.mail")
        let controller = DictationController(environment: env, settings: settings, history: history,
                                             minimum: .milliseconds(20), maximum: .milliseconds(180),
                                             frontmost: { target }) {
            clipboard = $0
        }
        var phases: [DictationController.Phase] = []
        let observation = controller.$phase.sink { phases.append($0) }
        defer { observation.cancel() }

        controller.handle(.released)
        controller.handle(.pressed)
        controller.handle(.released)
        await controller.waitUntilIdle()
        try expect(phases == [.idle, .recording, .idle] && history.items.isEmpty, "Short tap")

        phases.removeAll()
        controller.handle(.pressed)
        try await Task.sleep(for: .milliseconds(30))
        controller.handle(.released)
        await controller.waitUntilIdle()
        try expect(phases == [.recording, .transcribing, .cleaning, .inserting, .idle], "Push-to-talk phases")
        let request = await cleaner.last
        try expect(request?.style == .casual && request?.dictionary == restored.dictionary
                   && request?.snippets == restored.snippets, "Cleanup settings")
        let recordedOptions = await asr.options
        try expect(recordedOptions?.vocabulary == ["Blurt"], "Vocabulary bias")
        try expect(history.items.first?.finalText == "Cleaned", "History append")
        let timing = controller.lastTiming
        try expect(timing != nil && history.items.first?.timing == timing
                   && (timing?.asrSeconds ?? -1) >= 0, "Record release-to-insertion timing")

        controller.handle(.pressed)
        controller.handle(.toggleHandsFree)
        controller.handle(.released)
        try await Task.sleep(for: .milliseconds(30))
        try expect(controller.phase == .recording, "Hands-free latch ignores release")
        controller.handle(.toggleHandsFree)
        await controller.waitUntilIdle()
        try expect(history.items.count == 2, "Hands-free toggle stops")

        await asr.enableStreaming()
        await inserter.failNext()
        controller.handle(.commandPressed)
        try await Task.sleep(for: .milliseconds(30))
        try expect(controller.partial == "Strea", "Streaming partial transcript")
        controller.handle(.commandReleased)
        await controller.waitUntilIdle()
        let command = await cleaner.last
        try expect(command?.mode == .command && command?.context.selectedText == "Selected"
                   && command?.rawTranscript == "Streamed", "Streaming command request")
        try expect(clipboard == "Cleaned" && controller.notice?.contains("clipboard") == true, "Insertion fallback")

        controller.handle(.pressed)
        try await Task.sleep(for: .milliseconds(30))
        let activeStream = await asr.latestStream
        controller.handle(.cancel)
        await controller.waitUntilIdle()
        let streamCancelled = await activeStream?.wasCancelled
        try expect(streamCancelled == true, "Cancel active streaming session")
        try expect(controller.phase == .idle && controller.notice == "Cancelled" && history.items.count == 3,
                   "Cancel while recording")

        settings.preferences.settings.cleanupEnabled = false
        settings.preferences.settings.saveHistory = false
        phases.removeAll()
        controller.handle(.toggleHandsFree)
        await controller.waitUntilIdle()
        try expect(phases == [.recording, .transcribing, .inserting, .idle]
                   && controller.lastTranscript == "Streamed" && history.items.count == 3,
                   "Maximum duration and disabled cleanup/history")

        let previousInsertions = await inserter.insertions
        clipboard = ""
        controller.handle(.pressed)
        try await Task.sleep(for: .milliseconds(30))
        target = .init(pid: 456, bundleID: "test.mail")
        controller.handle(.released)
        await controller.waitUntilIdle()
        let insertions = await inserter.insertions
        try expect(controller.notice == "Copied — switched apps" && clipboard == "Streamed"
                   && insertions == previousInsertions, "Copy when the frontmost process changes")

        controller.practice()
        try await Task.sleep(for: .milliseconds(30))
        controller.practice()
        await controller.waitUntilIdle()
        try expect(controller.practiceText == "Streamed" && history.items.count == 3, "Practice")

        await asr.setReady(false)
        controller.handle(.pressed)
        await controller.waitUntilIdle()
        try expect(controller.notice?.contains("not ready") == true && controller.phase == .idle, "Model readiness")
        await controller.prepareModels()
        try expect(controller.modelsReady && controller.modelProgress == nil, "Model preparation")

        await asr.pauseTranscription()
        controller.handle(.pressed)
        try await Task.sleep(for: .milliseconds(30))
        controller.handle(.released)
        for _ in 0..<100 where controller.phase != .transcribing {
            try await Task.sleep(for: .milliseconds(1))
        }
        try expect(controller.phase == .transcribing, "Transcription starts")
        controller.handle(.cancel)
        await controller.waitUntilIdle()
        try expect(controller.notice == "Cancelled" && controller.phase == .idle, "Cancel during transcription")

        await asr.resumeTranscription()
        await cleaner.pauseCleanup()
        settings.preferences.settings.cleanupEnabled = true
        controller.handle(.pressed)
        try await Task.sleep(for: .milliseconds(30))
        controller.handle(.released)
        for _ in 0..<100 where controller.phase != .cleaning {
            try await Task.sleep(for: .milliseconds(1))
        }
        try expect(controller.phase == .cleaning, "Cleanup starts")
        controller.handle(.cancel)
        await controller.waitUntilIdle()
        try expect(controller.notice == "Cancelled" && controller.phase == .idle && history.items.count == 3,
                   "Cancel during cleanup")

        var live = env
        live.configuredSettings = settings.preferences.settings
        let reconfigurable = DictationController(environment: live, settings: settings, history: history)
        settings.preferences.settings.asrModelID = "whisper-large-v3-turbo"
        await Task.yield()
        reconfigurable.handle(.pressed)
        try expect(reconfigurable.environment.transcriber.descriptor.id == "whisper-large-v3-turbo",
                   "Apply idle ASR change")
        settings.preferences.settings.asrModelID = "parakeet-tdt-0.6b-v3"
        settings.preferences.settings.cleanupEnabled = false
        try expect(reconfigurable.environment.transcriber.descriptor.id == "whisper-large-v3-turbo",
                   "Keep ASR during dictation")
        reconfigurable.handle(.cancel)
        await reconfigurable.waitUntilIdle()
        try expect(reconfigurable.environment.transcriber.descriptor.id == "parakeet-tdt-0.6b-v3"
                   && reconfigurable.environment.cleaner.descriptor.id == "rule-based",
                   "Apply pending model changes after dictation")

        var denied = env
        denied.recorder = DeniedRecorder()
        let blocked = DictationController(environment: denied, settings: settings, history: history)
        blocked.handle(.pressed)
        await blocked.waitUntilIdle()
        try expect(blocked.notice?.contains("Microphone") == true, "Permission error")

        let reopened = HistoryStore(url: database)
        try expect(reopened.items == history.items && reopened.percentile(0.95) >= reopened.percentile(0.5),
                   "History round trip and percentiles")
        if let id = reopened.items.first?.id { reopened.delete(id) }
        try expect(reopened.items.count == 2, "Delete history item")
        reopened.clear()
        try expect(HistoryStore(url: database).items.isEmpty, "Clear history")
    }
}

private struct TestContext: ContextProvider {
    func currentContext() async -> DictationContext {
        .init(appName: "Mail", category: .email, selectedText: "Selected")
    }
}

private actor TestInserter: TextInserter {
    private var failing = false
    private(set) var insertions = 0
    func failNext() { failing = true }
    func insert(_ text: String) throws {
        insertions += 1
        if failing {
            failing = false
            throw BlurtError.insertionFailed("Test failure")
        }
    }
}

private actor TestCleaner: TextCleaner {
    nonisolated let descriptor = MockCleaner().descriptor
    var last: CleanupRequest?
    private var paused = false
    func pauseCleanup() { paused = true }
    var isReady: Bool { true }
    func prepare(progress: @escaping @Sendable (Double) -> Void) { progress(1) }
    func clean(_ request: CleanupRequest) async throws -> CleanupResult {
        last = request
        if paused { try await Task.sleep(for: .seconds(10)) }
        return .init(text: "Cleaned")
    }
}

private actor TestASR: Transcriber {
    nonisolated let descriptor = MockTranscriber().descriptor
    var options: TranscriptionOptions?
    var isReady = true
    private var streaming = false
    private(set) var latestStream: TestStream?
    private var paused = false
    func setReady(_ ready: Bool) { isReady = ready }
    func enableStreaming() { streaming = true }
    func pauseTranscription() { streaming = false; paused = true }
    func resumeTranscription() { paused = false }
    func prepare(progress: @escaping @Sendable (Double) -> Void) { isReady = true; progress(1) }
    func transcribe(_ audio: AudioBuffer, options: TranscriptionOptions) async throws -> TranscriptionResult {
        self.options = options
        if paused { try await Task.sleep(for: .seconds(10)) }
        return .init(text: "Raw")
    }
    func makeStreamingSession(options: TranscriptionOptions) -> (any StreamingTranscriptionSession)? {
        guard streaming else { return nil }
        let session = TestStream()
        latestStream = session
        return session
    }
}

private actor TestStream: StreamingTranscriptionSession {
    private var hasChunk = false
    private(set) var wasCancelled = false
    func cancel() {
        wasCancelled = true
        hasChunk = false
    }
    func append(_ chunk: AudioBuffer) async throws { hasChunk = !chunk.samples.isEmpty }
    func partialText() async -> String { hasChunk ? "Strea" : "" }
    func finish() async throws -> TranscriptionResult { .init(text: hasChunk ? "Streamed" : "") }
}

private final class DeniedRecorder: AudioRecorder {
    func start() async throws -> AsyncStream<AudioEvent> { throw BlurtError.permissionDenied(.microphone) }
    func stop() async -> AudioBuffer { .empty }
    func cancel() async {}
    func prewarm() async throws {}
}
