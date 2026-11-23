import BlurtCore
import Combine
import Foundation
import os

@MainActor
enum AppLogicTests {
    struct Failure: Error { let message: String }

    static func run() async -> Bool {
        do {
            try exerciseBarPlacement()
            try exerciseDictationStats()
            try await exercise()
            try await exerciseShortcuts()
            try await exerciseMeetings()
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

    private static func exerciseBarPlacement() throws {
        let size = CGSize(width: 40, height: 8)
        let visible = CGRect(x: -1440, y: 45, width: 1440, height: 850)
        let idle = DictationBar.frame(for: size, in: visible)
        try expect(idle == CGRect(x: -740, y: 55, width: 40, height: 8), "Center above the bottom Dock")
        let autoHide = visible.offsetBy(dx: 0, dy: -45)
        try expect(DictationBar.frame(for: size, in: autoHide).minY == 10, "Follow the visible frame")
        try expect(DictationBar.contains(CGPoint(x: idle.minX + 1, y: idle.midY), in: idle),
                   "Accept clicks on a round end")
        try expect(!DictationBar.contains(CGPoint(x: idle.minX + 1, y: idle.minY + 1), in: idle),
                   "Pass clicks through the rounded corner")
        try expect(!DictationBar.contains(CGPoint(x: idle.midX, y: idle.maxY + 1), in: idle),
                   "Pass clicks through outside the pill")

        let narrow = CGRect(x: 0, y: 0, width: 600, height: 800)
        let indicator = CGRect(x: 442, y: 24, width: 142, height: 52)
        let notice = DictationBar.frame(for: CGSize(width: 366, height: 44), in: narrow, avoiding: indicator)
        try expect(notice.midX == narrow.midX && notice.minY == indicator.maxY + 8,
                   "Move above the meeting indicator on a narrow display")
        try expect(DictationBar.frame(for: size, in: narrow, avoiding: indicator).minY == 10,
                   "Keep the idle pill at the bottom when the meeting indicator is clear")
    }

    private static func exerciseDictationStats() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.firstWeekday = 2
        let now = Date(timeIntervalSince1970: 1_736_164_800) // Monday, 6 Jan 2025, 12:00 UTC
        func item(_ daysAgo: Double, _ text: String, spoken: String = "", seconds: Double = 0) -> HistoryItem {
            HistoryItem(date: now.addingTimeInterval(-daysAgo * 86_400), appName: nil,
                        rawTranscript: spoken, finalText: text, audioSeconds: seconds,
                        asrSeconds: 0, cleanupSeconds: 0, totalLatencySeconds: 0)
        }
        let items = [
            item(0, "Personal note", spoken: "one two three four", seconds: 30),
            item(1, "three separate words", spoken: "five six seven eight nine ten", seconds: 10),
            item(1, "one", spoken: "skip"),
            item(2, "the week before"),
            item(4, "old")
        ]
        let stats = DictationStats(items: items, now: now, calendar: calendar)
        try expect(stats.totalWords == 10 && stats.wordsThisWeek == 2, "Count saved words across the week boundary")
        try expect(stats.wordsPerMinute == 15, "Calculate WPM from spoken words and recording durations")
        try expect(stats.dayStreak == 3, "Count each day once and stop at the first gap")
        let yesterday = DictationStats(items: Array(items.dropFirst()), now: now, calendar: calendar)
        try expect(yesterday.dayStreak == 2, "Keep the streak through today if yesterday was active")
        let old = DictationStats(items: [items[4]], now: now, calendar: calendar)
        try expect(old.dayStreak == 0 && old.wordsPerMinute == nil, "Expire old streaks and omit WPM without recording time")

        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        let clockChange = calendar.date(from: DateComponents(year: 2018, month: 11, day: 4, hour: 12))!
        var clockChangeItems = Array(items.prefix(2))
        clockChangeItems[0].date = clockChange
        clockChangeItems[1].date = clockChange.addingTimeInterval(-86_400)
        try expect(DictationStats(items: clockChangeItems, now: clockChange, calendar: calendar).dayStreak == 2,
                   "Keep the streak when the clock moves forward at midnight")
    }

    private static func exerciseShortcuts() async throws {
        let suite = "BlurtShortcutTests.\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else { throw Failure(message: "Open shortcut defaults") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        var environment = AppEnvironment.mock
        let hotkeys = TestHotkeys()
        environment.hotkeys = hotkeys
        let settings = SettingsStore(defaults: defaults)
        let history = HistoryStore(url: folder.appendingPathComponent("history.sqlite"))
        let controller = DictationController(environment: environment, settings: settings, history: history)
        controller.start()
        try expect(hotkeys.shortcuts == .init(dictation: .fn), "Start with default shortcut")

        let handsFree = HotkeyBinding(keyCode: 96, modifiers: [])
        settings.preferences.settings.handsFreeHotkey = handsFree
        let updated = HotkeyShortcuts(dictation: .fn, handsFree: handsFree)
        for _ in 0..<100 where hotkeys.shortcuts != updated {
            try await Task.sleep(for: .milliseconds(1))
        }
        try expect(hotkeys.shortcuts == updated, "Restart when the hands-free shortcut changes")

        controller.setShortcutRecording(true)
        try expect(hotkeys.shortcuts == nil, "Pause the hotkey monitor during recording")
        settings.preferences.settings.hotkey = .rightOption
        settings.preferences.settings.commandHotkey = .rightCommand
        await Task.yield()
        try expect(hotkeys.shortcuts == nil, "Keep the monitor paused while saving shortcuts")
        controller.setShortcutRecording(false)
        try expect(hotkeys.shortcuts == .init(dictation: .rightOption, handsFree: handsFree, command: .rightCommand),
                   "Resume with the new shortcuts")
    }

    private static func exerciseMeetings() async throws {
        let suite = "BlurtMeetingTests.\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else { throw Failure(message: "Open meeting defaults") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let store = MeetingStore(root: folder)
        let controller = MeetingController(environment: .mock, store: store, defaults: defaults)
        let settings = SettingsStore(defaults: defaults).preferences.settings
        var phases: [MeetingController.Phase] = []
        let observer = controller.$phase.sink { phases.append($0) }
        defer { observer.cancel() }
        await controller.requestStart(settings: settings, vocabulary: [])
        try expect(controller.permissionSheet && controller.phase == .idle, "Meeting permission sheet")
        await controller.resolvePermission(request: true, settings: settings, vocabulary: [])
        guard let id = controller.activeID else { throw Failure(message: "Start meeting") }
        controller.rename(id, to: "Release")
        controller.edit(id) { $0.userNotes = "## Choose a pilot date" }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(6)
        while clock.now < deadline && controller.selected?.transcript.segments.first?.isFinal != true {
            try await Task.sleep(for: .milliseconds(25))
        }
        let segments = controller.selected?.transcript.segments ?? []
        try expect(segments.first?.isFinal == true && segments.filter { $0.speaker == "Me" }.count == 1,
                   "Replace the partial segment with the final segment")
        let autosaveDeadline = clock.now + .seconds(3)
        var saved = try store.list()
        while clock.now < autosaveDeadline && saved.first?.userNotes.isEmpty != false {
            try await Task.sleep(for: .milliseconds(25))
            saved = try store.list()
        }
        try expect(saved.first?.userNotes == "## Choose a pilot date", "Autosave meeting notes")
        await controller.togglePause()
        try expect(controller.phase == .paused && controller.levels.isEmpty, "Pause capture and clear levels")
        await controller.togglePause()
        await controller.stop()
        try expect(phases == [.idle, .starting, .recording, .paused, .recording, .summarising, .done],
                   "Meeting capture phases")
        let loaded = try store.list()
        try expect(loaded.first?.summary?.title == "Release" && loaded.first?.endedAt != nil, "Save final meeting summary")
        for query in ["Release", "pilot date", "Thursday"] {
            try expect(MeetingStore.search(query, in: loaded).map(\.id) == [id], "Search meeting title, notes, and transcript")
        }
        controller.edit(id) { $0.template = .standup; $0.speakerNames["Speaker 1"] = "Priya" }
        await controller.regenerate(id)
        let answer = try await controller.answer("When is the pilot?", id: id)
        try expect(controller.selected?.template == .standup && controller.selected?.speakerNames["Speaker 1"] == "Priya"
                   && answer?.contains("When is the pilot?") == true, "Regenerate meeting notes and ask a question")
        controller.delete(id)
        let remaining = try store.list()
        try expect(remaining.isEmpty && controller.selection == nil, "Delete saved meeting")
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
        settings.preferences.settings.showDictationBar = false
        settings.preferences.settings.playSounds = false
        settings.preferences.settings.styles[.email] = .casual
        settings.preferences.dictionary = [DictionaryEntry(written: "Blurt", spokenForms: ["blurt"])]
        settings.preferences.snippets = [Snippet(trigger: "sign off", expansion: "Thanks")]
        let restored = SettingsStore(defaults: defaults).preferences
        try expect(restored.settings == settings.preferences.settings
                   && restored.dictionary == settings.preferences.dictionary
                   && restored.snippets == settings.preferences.snippets, "Settings round trip")
        let encoded = try JSONEncoder().encode(restored)
        guard var legacy = try JSONSerialization.jsonObject(with: encoded) as? [String: Any],
              var legacySettings = legacy["settings"] as? [String: Any] else {
            throw Failure(message: "Read preferences JSON")
        }
        legacySettings.removeValue(forKey: "showDictationBar")
        legacy["settings"] = legacySettings
        legacy["onboarded"] = true
        defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: "BlurtPreferences")
        let migrated = SettingsStore(defaults: defaults).preferences
        var expectedSettings = restored.settings
        expectedSettings.showDictationBar = true
        try expect(migrated.settings == expectedSettings && migrated.dictionary == restored.dictionary
                   && migrated.snippets == restored.snippets && migrated.onboarded, "Load preferences from before the bar")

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
        try expect(controller.phase == .recording && controller.isHandsFree, "Hands-free latch ignores release")
        controller.toggleHandsFreeFromBar()
        await controller.waitUntilIdle()
        try expect(!controller.isHandsFree && history.items.count == 2, "Bar finishes hands-free dictation")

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
        controller.toggleHandsFreeFromBar()
        try expect(controller.phase == .recording && controller.isHandsFree, "Bar starts hands-free dictation")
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

private final class TestHotkeys: HotkeyMonitor {
    private let state = OSAllocatedUnfairLock<HotkeyShortcuts?>(initialState: nil)
    var shortcuts: HotkeyShortcuts? { state.withLock { $0 } }

    func start(shortcuts: HotkeyShortcuts) throws -> AsyncStream<HotkeyEvent> {
        state.withLock { $0 = shortcuts }
        return AsyncStream { $0.finish() }
    }

    func stop() { state.withLock { $0 = nil } }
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
