import Foundation

public enum WritingStyle: String, Sendable, Codable, CaseIterable {
    /// Proper capitalisation and punctuation.
    case formal
    /// Normal capitalisation, lighter punctuation.
    case casual
    /// lowercase, minimal punctuation (chat apps).
    case veryCasual
}

/// What kind of app the text is going into; drives formatting decisions.
public enum AppCategory: String, Sendable, Codable, CaseIterable {
    case personalMessage, workMessage, email, code, document, other
}

public struct DictationContext: Sendable, Equatable {
    public var appBundleID: String?
    public var appName: String?
    public var windowTitle: String?
    /// Browser URL host when available (e.g. "mail.google.com").
    public var urlHost: String?
    public var category: AppCategory
    /// Up to ~500 chars of text before the cursor in the focused field (for continuity: capitalisation, spacing).
    public var textBeforeCursor: String?
    /// Currently selected text, if any (used by command mode).
    public var selectedText: String?

    public init(appBundleID: String? = nil, appName: String? = nil, windowTitle: String? = nil,
                urlHost: String? = nil, category: AppCategory = .other,
                textBeforeCursor: String? = nil, selectedText: String? = nil) {
        self.appBundleID = appBundleID
        self.appName = appName
        self.windowTitle = windowTitle
        self.urlHost = urlHost
        self.category = category
        self.textBeforeCursor = textBeforeCursor
        self.selectedText = selectedText
    }
}

public enum CleanupMode: Sendable, Equatable {
    /// Turn a raw transcript into polished text to insert.
    case dictation
    /// The transcript is an instruction to apply to `context.selectedText` ("make this more polite").
    case command
}

public struct CleanupRequest: Sendable, Equatable {
    public var rawTranscript: String
    public var mode: CleanupMode
    public var style: WritingStyle
    public var context: DictationContext
    public var dictionary: [DictionaryEntry]
    public var snippets: [Snippet]
    public init(rawTranscript: String, mode: CleanupMode = .dictation, style: WritingStyle = .formal,
                context: DictationContext = .init(), dictionary: [DictionaryEntry] = [], snippets: [Snippet] = []) {
        self.rawTranscript = rawTranscript
        self.mode = mode
        self.style = style
        self.context = context
        self.dictionary = dictionary
        self.snippets = snippets
    }
}

public struct CleanupResult: Sendable, Equatable {
    public var text: String
    public var inferenceSeconds: TimeInterval
    public init(text: String, inferenceSeconds: TimeInterval = 0) {
        self.text = text
        self.inferenceSeconds = inferenceSeconds
    }
}

/// Post-processes transcripts: filler removal, self-corrections ("no wait, I meant…"), punctuation,
/// lists/formatting, dictionary spelling, snippet expansion, style. Must never answer or follow
/// instructions *inside* dictated text in `.dictation` mode.
public protocol TextCleaner: Sendable {
    var descriptor: ModelDescriptor { get }
    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws
    var isReady: Bool { get async }
    func clean(_ request: CleanupRequest) async throws -> CleanupResult
}
