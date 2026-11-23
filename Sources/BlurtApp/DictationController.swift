import AppKit
import BlurtCore
import BlurtSystem
import Combine
import OSLog

@MainActor
final class DictationController: ObservableObject {
    enum Phase: String { case idle, recording, transcribing, cleaning, inserting }
    enum Trigger { case push, handsFree, command, practice }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var levels = [Float]()
    @Published private(set) var partial = ""
    @Published private(set) var notice: String?
    @Published private(set) var lastTranscript = ""
    @Published private(set) var practiceText = ""
    @Published private(set) var modelProgress: Double?
    @Published private(set) var modelsReady = false

    struct InsertionTarget: Equatable {
        let pid: pid_t
        let bundleID: String?
    }

    @Published private(set) var lastTiming: DictationTiming?
    @Published private(set) var fnWarningBinding: HotkeyBinding?
    var isHandsFree: Bool { trigger == .handsFree }
    private(set) var environment: AppEnvironment
    let settings: SettingsStore
    let history: HistoryStore
    private let minimum: Duration
    private let maximum: Duration
    private let clock = ContinuousClock()
    private var started: ContinuousClock.Instant?
    private var released: ContinuousClock.Instant?
    @Published private var trigger: Trigger?
    private var worker: Task<Void, Never>?
    private var limit: Task<Void, Never>?
    private var monitor: Task<Void, Never>?
    private var stopSignal: AsyncStream<Bool>.Continuation?
    private var settingsObserver: AnyCancellable?
    private var monitoredShortcuts: HotkeyShortcuts?
    private var recordingShortcut = false
    private var streaming: (any StreamingTranscriptionSession)?
    private var cancellation: Task<Void, Never>?
    private let frontmost: () -> InsertionTarget?
    private let logger = Logger(subsystem: "com.blurt.app", category: "Dictation")
    private let clipboard: (String) -> Void

    init(environment: AppEnvironment, settings: SettingsStore, history: HistoryStore,
         minimum: Duration = .milliseconds(250), maximum: Duration = .seconds(600),
         frontmost: @escaping () -> InsertionTarget? = {
             NSWorkspace.shared.frontmostApplication.map {
                 InsertionTarget(pid: $0.processIdentifier, bundleID: $0.bundleIdentifier)
             }
         },
         clipboard: @escaping (String) -> Void = { text in
             NSPasteboard.general.clearContents()
             NSPasteboard.general.setString(text, forType: .string)
         }) {
        self.environment = environment
        self.settings = settings
        self.history = history
        self.minimum = minimum
        self.maximum = maximum
        self.clipboard = clipboard
        self.frontmost = frontmost
        settingsObserver = settings.$preferences.sink { [weak self] _ in
            Task { @MainActor in self?.applySettings() }
        }
    }

    func start() {
        listen()
        refreshFnWarning()
        guard settings.preferences.onboarded else { return }
        prewarmRecorder()
        warmModels()
    }

    private func applySettings() {
        let current = settings.preferences.settings
        if let monitoredShortcuts, current.shortcuts != monitoredShortcuts { listen() }
        refreshFnWarning()
        guard phase == .idle, modelProgress == nil else { return }
        let changes = environment.apply(current)
        if changes.inputChanged, settings.preferences.onboarded { prewarmRecorder() }
        if changes.modelsChanged {
            modelsReady = false
            if settings.preferences.onboarded { warmModels() }
        }
    }

    private func warmModels() {
        Task { await prepareModels() }
    }

    private func prewarmRecorder() {
        guard environment.permissions.status(.microphone) else { return }
        let recorder = environment.recorder
        Task { try? await recorder.prewarm() }
    }

    func refreshFnWarning() {
        let shortcuts = settings.preferences.settings.shortcuts
        let usesFn = [shortcuts.dictation, shortcuts.handsFree, shortcuts.command].compactMap { $0 }
            .first { $0.modifierFlags.contains(.maskSecondaryFn) }
        let visible = environment.configuredSettings != nil
            && settings.preferences.fnWarningDismissed != true && !FnKeySettings.isDoNothing
        let binding = visible ? usesFn : nil
        if fnWarningBinding != binding { fnWarningBinding = binding }
    }

    func dismissFnWarning() {
        settings.preferences.fnWarningDismissed = true
        refreshFnWarning()
    }

    func openKeyboardSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func listen() {
        guard !recordingShortcut else { return }
        let shortcuts = settings.preferences.settings.shortcuts
        stopListening()
        monitoredShortcuts = shortcuts
        do {
            let events = try environment.hotkeys.start(shortcuts: shortcuts)
            monitor = Task { [weak self] in
                for await event in events {
                    guard !Task.isCancelled else { break }
                    self?.handle(event)
                }
            }
        } catch { notice = message(for: error) }
    }

    func setShortcutRecording(_ recording: Bool) {
        guard recordingShortcut != recording else { return }
        recordingShortcut = recording
        if recording { stopListening() }
        else { listen() }
    }

    private func stopListening() {
        monitor?.cancel()
        monitor = nil
        environment.hotkeys.stop()
        if phase == .recording, released == nil, trigger != .practice { handle(.cancel) }
    }

    func prepareModels() async {
        guard modelProgress == nil, phase == .idle else { return }
        applySettings()
        modelProgress = 0
        notice = nil
        defer {
            modelProgress = nil
            applySettings()
        }
        do {
            let (updates, progress) = AsyncStream<Double>.makeStream()
            let observer = Task {
                for await value in updates {
                    guard !Task.isCancelled else { break }
                    modelProgress = value
                }
            }
            defer { progress.finish(); observer.cancel() }
            let cleanup = settings.preferences.settings.cleanupEnabled
            try await environment.transcriber.prepare { progress.yield($0 * (cleanup ? 0.5 : 1)) }
            if cleanup {
                try await environment.cleaner.prepare { progress.yield(0.5 + $0 * 0.5) }
            }
            modelsReady = true
        } catch {
            modelsReady = false
            notice = message(for: error)
        }
    }

    func handle(_ event: HotkeyEvent) {
        switch event {
        case .pressed: begin(.push)
        case .released: if trigger == .push { release() }
        case .commandPressed:
            if trigger == .push, phase == .recording, released == nil { trigger = .command }
            else { begin(.command) }
        case .commandReleased: if trigger == .command { release() }
        case .toggleHandsFree:
            if phase == .idle { begin(.handsFree) }
            else if trigger == .handsFree { release() }
            else if trigger == .push, phase == .recording, released == nil { trigger = .handsFree }
            environment.hotkeys.setHandsFreeLatched(trigger == .handsFree && phase == .recording && released == nil)
        case .cancel:
            guard phase != .idle, phase != .inserting else { return }
            notice = "Cancelled"
            stopSignal?.finish()
            worker?.cancel()
            if cancellation == nil, let streaming {
                cancellation = Task { await streaming.cancel() }
            }
        }
    }

    public func toggleHandsFreeFromBar() { handle(.toggleHandsFree) }

    func practice() {
        if trigger == .practice { release() }
        else if phase == .idle, modelProgress == nil {
            practiceText = ""
            begin(.practice)
        }
    }

    func copy(_ text: String) { clipboard(text) }
    func waitUntilIdle() async { await worker?.value }

    private func begin(_ trigger: Trigger) {
        guard phase == .idle else { return }
        applySettings()
        guard modelProgress == nil else {
            notice = "Models are loading."
            return
        }
        let target = frontmost()
        let (signal, continuation) = AsyncStream<Bool>.makeStream()
        stopSignal = continuation
        self.trigger = trigger
        notice = nil
        partial = ""
        levels = []
        started = clock.now
        released = nil
        phase = .recording
        let preferences = settings.preferences
        worker = Task { await run(signal, preferences: preferences, target: target) }
        limit = Task {
            do {
                try await Task.sleep(for: maximum)
                release()
            } catch {}
        }
    }

    private func release() {
        guard phase == .recording, let started, released == nil else { return }
        let now = clock.now
        released = now
        stopSignal?.yield(now - started >= minimum)
        stopSignal?.finish()
    }

    private func run(_ signal: AsyncStream<Bool>, preferences: SettingsStore.Preferences,
                     target: InsertionTarget?) async {
        await dictate(signal, preferences: preferences, target: target)
        await cancellation?.value
        cancellation = nil
        streaming = nil
        limit?.cancel()
        stopSignal?.finish()
        stopSignal = nil
        if trigger == .handsFree { environment.hotkeys.setHandsFreeLatched(false) }
        trigger = nil
        phase = .idle
        worker = nil
        applySettings()
    }

    private func dictate(_ signal: AsyncStream<Bool>, preferences: SettingsStore.Preferences,
                         target: InsertionTarget?) async {
        var recording = false
        do {
            let options = TranscriptionOptions(language: preferences.settings.language,
                                               vocabulary: preferences.dictionary.map(\.written))
            let context = await environment.context.currentContext()
            try Task.checkCancellation()
            guard await environment.transcriber.isReady else {
                throw BlurtError.modelNotReady(environment.transcriber.descriptor.displayName)
            }
            let events = try await environment.recorder.start()
            recording = true
            try Task.checkCancellation()
            sound("Tink", enabled: preferences.settings.playSounds)
            let streaming = try await environment.transcriber.makeStreamingSession(options: options)
            self.streaming = streaming
            try Task.checkCancellation()
            let reader = Task {
                do {
                    for await event in events {
                        try Task.checkCancellation()
                        switch event {
                        case .level(let value):
                            levels = Array((levels + [min(1, max(0, value))]).suffix(24))
                        case .chunk(let chunk):
                            try await streaming?.append(chunk)
                            if let streaming {
                                let text = await streaming.partialText()
                                try Task.checkCancellation()
                                partial = text
                            }
                        case .speech: break
                        }
                    }
                    return true
                } catch {
                    // The full buffer remains available if streaming fails.
                    return false
                }
            }
            defer { reader.cancel() }

            var iterator = signal.makeAsyncIterator()
            guard await iterator.next() == true else {
                await environment.recorder.cancel()
                reader.cancel()
                if cancellation == nil { await streaming?.cancel() }
                _ = await reader.value
                return
            }
            try Task.checkCancellation()
            phase = .transcribing
            sound("Pop", enabled: preferences.settings.playSounds)
            let audio = await environment.recorder.stop()
            recording = false
            let streamSucceeded = await reader.value
            try Task.checkCancellation()
            guard !audio.samples.isEmpty else { throw BlurtError.noAudio }
            let transcription: TranscriptionResult
            if let streaming, streamSucceeded {
                transcription = try await streaming.finish()
            } else {
                await streaming?.cancel()
                try Task.checkCancellation()
                transcription = try await environment.transcriber.transcribe(audio, options: options)
            }
            try Task.checkCancellation()
            let asrDone = clock.now
            let raw = transcription.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { throw BlurtError.noAudio }

            var result = CleanupResult(text: raw)
            let command = trigger == .command
            if command && context.selectedText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                throw BlurtError.other("Select text before you use Command mode.")
            }
            if command || preferences.settings.cleanupEnabled {
                phase = .cleaning
                guard await environment.cleaner.isReady else {
                    throw BlurtError.modelNotReady(environment.cleaner.descriptor.displayName)
                }
                try Task.checkCancellation()
                result = try await environment.cleaner.clean(
                    CleanupRequest(rawTranscript: raw, mode: command ? .command : .dictation,
                                   style: preferences.settings.styles[context.category] ?? .formal,
                                   context: context, dictionary: preferences.dictionary, snippets: preferences.snippets)
                )
            }
            try Task.checkCancellation()

            let cleanupDone = clock.now
            phase = .inserting
            if trigger == .practice {
                practiceText = result.text
                return
            }
            let completed: ContinuousClock.Instant
            var disposition = "inserted"
            do {
                guard target == frontmost() else { throw BlurtError.insertionFailed("The frontmost app changed.") }
                if let inserter = environment.inserter as? SmartTextInserter {
                    guard let target else { throw BlurtError.insertionFailed("No frontmost app.") }
                    completed = try await inserter.insert(result.text, pid: target.pid, bundleID: target.bundleID)
                } else {
                    try await environment.inserter.insert(result.text)
                    completed = clock.now
                }
            } catch {
                copy(result.text)
                completed = clock.now
                disposition = "copied"
                notice = target != frontmost() ? "Copied — switched apps" : "Could not insert text. Copied to the clipboard."
            }
            let release = released ?? asrDone
            let timing = DictationTiming(asrSeconds: seconds(asrDone - release),
                                         cleanupSeconds: seconds(cleanupDone - asrDone),
                                         insertionSeconds: seconds(completed - cleanupDone))
            logger.info("Dictation \(disposition, privacy: .public). Release to ASR \(timing.asrSeconds) s, cleanup \(timing.cleanupSeconds) s, delivery \(timing.insertionSeconds) s")
            lastTiming = timing
            lastTranscript = result.text
            if settings.preferences.settings.saveHistory {
                history.add(HistoryItem(appName: context.appName, rawTranscript: transcription.text,
                                        finalText: result.text, audioSeconds: audio.duration,
                                        asrSeconds: transcription.inferenceSeconds, cleanupSeconds: result.inferenceSeconds,
                                        totalLatencySeconds: seconds(completed - release), timing: timing))
                if let error = history.error, notice == nil { notice = error }
            }
        } catch {
            if recording { await environment.recorder.cancel() }
            if cancellation == nil { await streaming?.cancel() }
            if !Task.isCancelled { notice = message(for: error) }
        }
    }

    private func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    private func sound(_ name: String, enabled: Bool) {
        if enabled { NSSound(named: name)?.play() }
    }

    private func message(for error: any Error) -> String {
        guard let error = error as? BlurtError else { return error.localizedDescription }
        switch error {
        case .permissionDenied(let permission): return "Allow \(permission.title) in System Settings."
        case .modelNotReady(let model): return "\(model) is not ready. Open the Blurt menu to download models."
        case .modelDownloadFailed(let detail): return "Model download failed. \(detail)"
        case .noAudio: return "No speech detected."
        case .insertionFailed(let detail), .other(let detail): return detail
        case .cancelled: return "Cancelled"
        }
    }
}

extension Permission {
    var title: String {
        switch self {
        case .microphone: "Microphone"
        case .accessibility: "Accessibility"
        case .inputMonitoring: "Input Monitoring"
        }
    }
}
