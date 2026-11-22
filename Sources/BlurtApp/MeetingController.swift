import BlurtCore
import Combine
import Foundation

@MainActor
final class MeetingController: ObservableObject {
    enum Phase { case idle, starting, recording, paused, summarising, done }
    struct Detection: Identifiable, Equatable {
        var id: String
        var name: String
    }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var meetings: [Meeting] = []
    @Published var selection: UUID?
    @Published private(set) var levels: [MeetingAudioSource: Float] = [:]
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var progress: Double = 0
    @Published var error: String?
    @Published private(set) var warning: String?
    @Published var permissionSheet = false
    @Published private(set) var detection: Detection?
    @Published var consentReminder: Bool { didSet { defaults.set(consentReminder, forKey: "meeting.consent") } }
    @Published var saveAudio: Bool { didSet { defaults.set(saveAudio, forKey: "meeting.audio") } }
    @Published var defaultTemplate: MeetingTemplate { didSet { defaults.set(defaultTemplate.rawValue, forKey: "meeting.template") } }
    @Published var modelID: String { didSet { defaults.set(modelID, forKey: "meeting.model") } }
    @Published var autoDetect: Bool {
        didSet {
            defaults.set(autoDetect, forKey: "meeting.detect")
            observeDetector()
        }
    }
    @Published var ignoredApps: [String] { didSet { defaults.set(ignoredApps, forKey: "meeting.ignore") } }

    private let store: MeetingStore
    private let environment: AppEnvironment
    private let defaults: UserDefaults
    private var session: (any MeetingSession)?
    private var events: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var detectorTask: Task<Void, Never>?
    private var promptTimeout: Task<Void, Never>?
    private var dirty: Set<UUID> = []
    private var started: ContinuousClock.Instant?
    private var accumulated: TimeInterval = 0
    private var pendingApp: Detection?
    private var changingPause = false
    private var summaryJob: UUID?
    private(set) var activeID: UUID?
    var selected: Meeting? { meetings.first { $0.id == selection } }
    var capturing: Bool { phase == .recording || phase == .paused }
    var busy: Bool { phase == .starting || capturing || phase == .summarising }
    var showConsent: Bool { consentReminder && capturing }

    init(environment: AppEnvironment, store: MeetingStore = .init(), defaults: UserDefaults = .standard) {
        self.environment = environment
        self.store = store
        self.defaults = defaults
        consentReminder = defaults.object(forKey: "meeting.consent") as? Bool ?? true
        saveAudio = defaults.bool(forKey: "meeting.audio")
        defaultTemplate = MeetingTemplate(rawValue: defaults.string(forKey: "meeting.template") ?? "") ?? .general
        modelID = defaults.string(forKey: "meeting.model") ?? "qwen3-8b-q4km"
        autoDetect = defaults.object(forKey: "meeting.detect") as? Bool ?? true
        ignoredApps = defaults.stringArray(forKey: "meeting.ignore") ?? []
        do { meetings = try store.list() } catch { self.error = error.localizedDescription }
        selection = meetings.first?.id
    }

    func requestStart(app: Detection? = nil, settings: BlurtSettings, vocabulary: [String]) async {
        guard !busy, !permissionSheet else { return }
        dismissDetection()
        pendingApp = app
        if !defaults.bool(forKey: "meeting.permissionAsked") {
            permissionSheet = true
        } else {
            phase = .starting
            await start(systemAudio: defaults.bool(forKey: "meeting.systemAudio"), settings: settings, vocabulary: vocabulary)
        }
    }

    func resolvePermission(request: Bool, settings: BlurtSettings, vocabulary: [String]) async {
        guard permissionSheet, !busy else { return }
        phase = .starting
        permissionSheet = false
        let allowed = request ? await environment.requestSystemAudioPermission() : false
        defaults.set(true, forKey: "meeting.permissionAsked")
        defaults.set(allowed, forKey: "meeting.systemAudio")
        await start(systemAudio: allowed, settings: settings, vocabulary: vocabulary)
    }

    private func start(systemAudio: Bool, settings: BlurtSettings, vocabulary: [String]) async {
        error = nil
        warning = systemAudio ? nil : "System audio is off. Blurt will use the microphone."
        var meeting = Meeting(appName: pendingApp?.name, template: defaultTemplate)
        let bundleIDs = pendingApp.map { [$0.id] }
        pendingApp = nil
        if saveAudio { meeting.audioURL = store.folder(meeting.id).appendingPathComponent("audio.m4a") }
        let session = environment.makeMeetingSession()
        do {
            try store.save(meeting)
            let stream = try await session.start(options: .init(captureSystemAudio: systemAudio, processBundleIDs: bundleIDs,
                inputDeviceUID: settings.inputDeviceUID, vocabulary: vocabulary, saveAudioTo: meeting.audioURL))
            self.session = session
            activeID = meeting.id
            meetings.insert(meeting, at: 0)
            selection = meeting.id
            accumulated = 0
            elapsed = 0
            started = .now
            phase = .recording
            events = Task { [weak self] in
                for await event in stream {
                    guard !Task.isCancelled else { return }
                    self?.consume(event, id: meeting.id)
                }
            }
            timer = Task { [weak self] in
                var ticks = 0
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    ticks += 1
                    self?.updateElapsed()
                    // Bound the save delay even if new segments and edits keep arriving.
                    if ticks.isMultiple(of: 2) { self?.flush() }
                }
            }
        } catch {
            await session.cancel()
            self.error = error.localizedDescription
            do { try store.delete(meeting.id) }
            catch { self.error = (self.error ?? "") + "\n" + error.localizedDescription }
            phase = .idle
        }
    }

    func togglePause() async {
        guard let session, capturing, !changingPause else { return }
        changingPause = true
        defer { changingPause = false }
        if phase == .recording {
            await session.pause()
            guard phase == .recording else { return }
            updateElapsed()
            accumulated = elapsed
            started = nil
            levels = [:]
            phase = .paused
            flush()
        } else {
            await session.resume()
            guard phase == .paused else { return }
            started = .now
            phase = .recording
        }
    }

    func stop() async {
        guard let session, let id = activeID, capturing else { return }
        phase = .summarising
        updateElapsed()
        started = nil
        progress = 0
        levels = [:]
        timer?.cancel()
        timer = nil
        edit(id) {
            $0.endedAt = Date()
            $0.transcript.duration = elapsed
        }
        flush()
        defer {
            events?.cancel()
            events = nil
            self.session = nil
            activeID = nil
            phase = .done
        }
        do {
            let transcript = try await session.stop()
            events?.cancel()
            edit(id) {
                $0.transcript = transcript
                if let url = $0.audioURL, !FileManager.default.fileExists(atPath: url.path) {
                    $0.audioURL = nil
                }
            }
            flush()
            await generate(id)
        } catch {
            await session.cancel()
            flush()
            self.error = error.localizedDescription
        }
    }

    func regenerate(_ id: UUID) async {
        guard !busy, meetings.contains(where: { $0.id == id }) else { return }
        activeID = id
        error = nil
        phase = .summarising
        progress = 0
        defer { activeID = nil; phase = .done }
        await generate(id)
    }

    private func generate(_ id: UUID) async {
        guard let request = request(for: id) else { return }
        let job = UUID()
        summaryJob = job
        defer { summaryJob = nil }
        let summarizer = environment.makeMeetingSummarizer(modelID)
        do {
            try await summarizer.prepare { [weak self] value in
                Task { @MainActor in
                    guard self?.summaryJob == job else { return }
                    self?.progress = max(self?.progress ?? 0, value * 0.2)
                }
            }
            let summary = try await summarizer.summarize(request) { [weak self] value in
                Task { @MainActor in
                    guard self?.summaryJob == job else { return }
                    self?.progress = max(self?.progress ?? 0, 0.2 + value * 0.8)
                }
            }
            edit(id) {
                $0.summary = summary
                if $0.title.isEmpty { $0.title = summary.title }
            }
        } catch { self.error = error.localizedDescription }
    }

    func answer(_ question: String, id: UUID) async throws -> String? {
        guard let request = request(for: id) else { return nil }
        let summarizer = environment.makeMeetingSummarizer(modelID)
        try await summarizer.prepare { _ in }
        return try await summarizer.answer(question: question, about: request)
    }

    private func request(for id: UUID) -> MeetingSummaryRequest? {
        guard let meeting = meetings.first(where: { $0.id == id }) else { return nil }
        return .init(title: meeting.title.isEmpty ? nil : meeting.title, transcript: meeting.transcript,
                     userNotes: meeting.userNotes, template: meeting.template, speakerNames: meeting.speakerNames)
    }

    func edit(_ id: UUID, _ change: (inout Meeting) -> Void) {
        guard let index = meetings.firstIndex(where: { $0.id == id }) else { return }
        change(&meetings[index])
        dirty.insert(id)
        if id != activeID || !capturing { flush() }
    }

    func rename(_ id: UUID, to title: String) { edit(id) { $0.title = title } }

    func delete(_ id: UUID) {
        guard activeID != id else { return }
        do {
            try store.delete(id)
            dirty.remove(id)
            meetings.removeAll { $0.id == id }
            if selection == id { selection = meetings.first?.id }
        } catch { self.error = error.localizedDescription }
    }

    func flush() {
        for id in Array(dirty) {
            guard let meeting = meetings.first(where: { $0.id == id }) else { continue }
            do {
                try store.save(meeting)
                dirty.remove(id)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func consume(_ event: MeetingEvent, id: UUID) {
        switch event {
        case .level(let source, let value):
            if phase == .recording { levels[source] = value }
        case .segment(let segment):
            guard capturing else { return }
            edit(id) {
                if let index = $0.transcript.segments.firstIndex(where: { $0.id == segment.id }) {
                    $0.transcript.segments[index] = segment
                } else {
                    $0.transcript.segments.append(segment)
                }
            }
        case .warning(let message): warning = message
        }
    }

    private func updateElapsed() {
        guard let started else { return }
        let time = started.duration(to: .now).components
        elapsed = accumulated + Double(time.seconds) + Double(time.attoseconds) / 1e18
        if let activeID, let index = meetings.firstIndex(where: { $0.id == activeID }) {
            meetings[index].transcript.duration = elapsed
            dirty.insert(activeID)
        }
    }

    func observeDetector() {
        detectorTask?.cancel()
        environment.meetingDetector.stop()
        dismissDetection()
        guard autoDetect else { return }
        let stream = environment.meetingDetector.start()
        detectorTask = Task { [weak self] in
            for await event in stream {
                guard !Task.isCancelled else { return }
                self?.handleDetection(event)
            }
        }
    }

    private func handleDetection(_ event: MeetingDetectionEvent) {
        switch event {
        case .started(let appName, let bundleID):
            guard !busy, !permissionSheet, !ignoredApps.contains(bundleID) else { return }
            dismissDetection()
            detection = .init(id: bundleID, name: appName)
            promptTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                self?.dismissDetection()
            }
        case .ended(let bundleID):
            if detection?.id == bundleID { dismissDetection() }
        }
    }

    func dismissDetection(ignore: Bool = false) {
        if ignore, let detection, !ignoredApps.contains(detection.id) { ignoredApps.append(detection.id) }
        promptTimeout?.cancel()
        detection = nil
    }
}
