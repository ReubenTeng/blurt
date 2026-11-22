import Foundation

// MARK: - Meeting notes (WS7). Granola-style: record mic + system audio, live transcript with speakers,
// the user types rough notes alongside, and a local LLM turns notes + transcript into enhanced notes.

/// Which physical stream a segment came from. Mic = the user; system = everyone else on the call.
public enum MeetingAudioSource: String, Sendable, Codable, CaseIterable {
    case microphone, system
}

public struct TranscriptSegment: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    /// Seconds from meeting start.
    public var start: TimeInterval
    public var end: TimeInterval
    public var source: MeetingAudioSource
    /// Stable within a meeting: "Me" for microphone, "Speaker 1", "Speaker 2"… for diarized system audio.
    /// Users can rename speakers; the app maps labels → display names.
    public var speaker: String
    public var text: String
    /// Partial segments may be replaced (same `id`) until final.
    public var isFinal: Bool

    public init(id: UUID = UUID(), start: TimeInterval, end: TimeInterval, source: MeetingAudioSource,
                speaker: String, text: String, isFinal: Bool) {
        self.id = id
        self.start = start
        self.end = end
        self.source = source
        self.speaker = speaker
        self.text = text
        self.isFinal = isFinal
    }
}

public struct MeetingCaptureOptions: Sendable, Equatable {
    public var captureSystemAudio: Bool
    /// Restrict system-audio capture to these apps (e.g. Zoom); nil = all system audio.
    public var processBundleIDs: [String]?
    public var inputDeviceUID: String?
    public var language: String?
    public var vocabulary: [String]
    /// Persist raw audio (m4a) alongside the meeting for re-transcription; off by default.
    public var saveAudioTo: URL?

    public init(captureSystemAudio: Bool = true, processBundleIDs: [String]? = nil, inputDeviceUID: String? = nil,
                language: String? = nil, vocabulary: [String] = [], saveAudioTo: URL? = nil) {
        self.captureSystemAudio = captureSystemAudio
        self.processBundleIDs = processBundleIDs
        self.inputDeviceUID = inputDeviceUID
        self.language = language
        self.vocabulary = vocabulary
        self.saveAudioTo = saveAudioTo
    }
}

public enum MeetingEvent: Sendable {
    /// 0...1 level per source, ~15 Hz, for the live meter.
    case level(MeetingAudioSource, Float)
    /// New or updated (same id) transcript segment.
    case segment(TranscriptSegment)
    /// Non-fatal problem (e.g. system audio unavailable → mic only).
    case warning(String)
}

public struct MeetingTranscript: Sendable, Codable, Equatable {
    public var segments: [TranscriptSegment]
    public var duration: TimeInterval
    public init(segments: [TranscriptSegment], duration: TimeInterval) {
        self.segments = segments
        self.duration = duration
    }
}

/// Owns capture + live transcription + diarization for one meeting at a time.
public protocol MeetingSession: AnyObject, Sendable {
    func start(options: MeetingCaptureOptions) async throws -> AsyncStream<MeetingEvent>
    func pause() async
    func resume() async
    /// Stops capture, flushes pending audio, runs a final diarization/cleanup pass, returns final segments.
    func stop() async throws -> MeetingTranscript
    func cancel() async
}

/// Notices when a call starts/ends in a known meeting app so the UI can offer to take notes.
public enum MeetingDetectionEvent: Sendable, Equatable {
    case started(appName: String, bundleID: String)
    case ended(bundleID: String)
}

public protocol MeetingDetector: AnyObject, Sendable {
    func start() -> AsyncStream<MeetingDetectionEvent>
    func stop()
}

// MARK: Summaries

public enum MeetingTemplate: String, Sendable, Codable, CaseIterable {
    case general, oneOnOne, standup, interview, salesCall, lecture
}

public struct ActionItem: Sendable, Codable, Hashable {
    public var owner: String?
    public var text: String
    public var due: String?
    public init(owner: String? = nil, text: String, due: String? = nil) {
        self.owner = owner
        self.text = text
        self.due = due
    }
}

public struct MeetingSummaryRequest: Sendable, Equatable {
    public var title: String?
    public var transcript: MeetingTranscript
    /// The user's rough notes (Markdown). These steer emphasis: everything the user wrote must be covered.
    public var userNotes: String
    public var template: MeetingTemplate
    /// Display names for speaker labels ("Speaker 1" → "Priya") when known.
    public var speakerNames: [String: String]
    public var customInstructions: String?

    public init(title: String? = nil, transcript: MeetingTranscript, userNotes: String = "",
                template: MeetingTemplate = .general, speakerNames: [String: String] = [:],
                customInstructions: String? = nil) {
        self.title = title
        self.transcript = transcript
        self.userNotes = userNotes
        self.template = template
        self.speakerNames = speakerNames
        self.customInstructions = customInstructions
    }
}

public struct MeetingSummary: Sendable, Codable, Equatable {
    /// Suggested title if the user didn't give one.
    public var title: String
    /// 2–4 sentence overview.
    public var overview: String
    /// The user's notes expanded with transcript detail (Markdown, headings + bullets). The main artifact.
    public var enhancedNotes: String
    public var decisions: [String]
    public var actionItems: [ActionItem]
    public var openQuestions: [String]
    public var modelID: String
    public var generationSeconds: TimeInterval

    public init(title: String, overview: String, enhancedNotes: String, decisions: [String] = [],
                actionItems: [ActionItem] = [], openQuestions: [String] = [], modelID: String,
                generationSeconds: TimeInterval = 0) {
        self.title = title
        self.overview = overview
        self.enhancedNotes = enhancedNotes
        self.decisions = decisions
        self.actionItems = actionItems
        self.openQuestions = openQuestions
        self.modelID = modelID
        self.generationSeconds = generationSeconds
    }
}

public protocol MeetingSummarizer: Sendable {
    var descriptor: ModelDescriptor { get }
    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws
    var isReady: Bool { get async }
    /// Must handle multi-hour transcripts (chunk/map-reduce beyond the context window). Progress 0...1.
    func summarize(_ request: MeetingSummaryRequest,
                   progress: @escaping @Sendable (Double) -> Void) async throws -> MeetingSummary
    /// Free-form Q&A over one meeting ("what did Priya say about pricing?").
    func answer(question: String, about request: MeetingSummaryRequest) async throws -> String
}

// MARK: Persistence model (stored by the app)

public struct Meeting: Sendable, Codable, Identifiable, Equatable {
    public var id: UUID
    public var title: String
    public var startedAt: Date
    public var endedAt: Date?
    public var appName: String?
    public var template: MeetingTemplate
    public var transcript: MeetingTranscript
    public var userNotes: String
    public var speakerNames: [String: String]
    public var summary: MeetingSummary?
    public var audioURL: URL?

    public init(id: UUID = UUID(), title: String = "", startedAt: Date = Date(), endedAt: Date? = nil,
                appName: String? = nil, template: MeetingTemplate = .general,
                transcript: MeetingTranscript = .init(segments: [], duration: 0), userNotes: String = "",
                speakerNames: [String: String] = [:], summary: MeetingSummary? = nil, audioURL: URL? = nil) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.appName = appName
        self.template = template
        self.transcript = transcript
        self.userNotes = userNotes
        self.speakerNames = speakerNames
        self.summary = summary
        self.audioURL = audioURL
    }
}

public extension BlurtPaths {
    /// ~/Library/Application Support/Blurt/Meetings — one folder per meeting id (meeting.json, optional audio.m4a).
    static var meetings: URL { appSupport.appendingPathComponent("Meetings", isDirectory: true) }
}

// MARK: Mocks for parallel development

public final class MockMeetingSummarizer: MeetingSummarizer {
    public let descriptor = ModelDescriptor(id: "mock-summary", kind: .llm, displayName: "Mock Summary", sizeBytes: 0)
    public init() {}
    public func prepare(progress: @escaping @Sendable (Double) -> Void) async throws { progress(1) }
    public var isReady: Bool { get async { true } }
    public func summarize(_ request: MeetingSummaryRequest,
                          progress: @escaping @Sendable (Double) -> Void) async throws -> MeetingSummary {
        progress(1)
        let text = request.transcript.segments.map(\.text).joined(separator: " ")
        return MeetingSummary(title: request.title ?? "Meeting", overview: String(text.prefix(200)),
                              enhancedNotes: "## Notes\n" + (request.userNotes.isEmpty ? "- " + String(text.prefix(120)) : request.userNotes),
                              actionItems: [ActionItem(owner: "Me", text: "Follow up")], modelID: descriptor.id)
    }
    public func answer(question: String, about request: MeetingSummaryRequest) async throws -> String {
        "Mock answer to: \(question)"
    }
}
