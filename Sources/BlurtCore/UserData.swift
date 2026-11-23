import Foundation

/// A custom word/phrase. `spokenForms` are what ASR tends to produce ("cube cuttle"); `written` is the
/// correct spelling ("kubectl"). If `spokenForms` is empty the entry is just vocabulary biasing.
public struct DictionaryEntry: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var written: String
    public var spokenForms: [String]
    public init(id: UUID = UUID(), written: String, spokenForms: [String] = []) {
        self.id = id
        self.written = written
        self.spokenForms = spokenForms
    }
}

/// Voice shortcut: saying `trigger` inserts `expansion` (e.g. "my calendar link" -> URL).
public struct Snippet: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var trigger: String
    public var expansion: String
    public init(id: UUID = UUID(), trigger: String, expansion: String) {
        self.id = id
        self.trigger = trigger
        self.expansion = expansion
    }
}

public struct DictationTiming: Sendable, Codable, Hashable {
    public var asrSeconds: Double
    public var cleanupSeconds: Double
    public var insertionSeconds: Double

    public init(asrSeconds: Double, cleanupSeconds: Double, insertionSeconds: Double) {
        self.asrSeconds = asrSeconds
        self.cleanupSeconds = cleanupSeconds
        self.insertionSeconds = insertionSeconds
    }
}

public struct HistoryItem: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var date: Date
    public var appName: String?
    public var rawTranscript: String
    public var finalText: String
    public var audioSeconds: Double
    public var asrSeconds: Double
    public var cleanupSeconds: Double
    public var totalLatencySeconds: Double
    public var timing: DictationTiming?
    public init(id: UUID = UUID(), date: Date = Date(), appName: String?, rawTranscript: String, finalText: String,
                audioSeconds: Double, asrSeconds: Double, cleanupSeconds: Double, totalLatencySeconds: Double,
                timing: DictationTiming? = nil) {
        self.id = id
        self.date = date
        self.appName = appName
        self.rawTranscript = rawTranscript
        self.finalText = finalText
        self.audioSeconds = audioSeconds
        self.asrSeconds = asrSeconds
        self.cleanupSeconds = cleanupSeconds
        self.totalLatencySeconds = totalLatencySeconds
        self.timing = timing
    }
}

public struct BlurtSettings: Sendable, Codable, Equatable {
    public var hotkey: HotkeyBinding = .fn
    public var handsFreeHotkey: HotkeyBinding?
    public var commandHotkey: HotkeyBinding?
    public var asrModelID: String = "parakeet-tdt-0.6b-v3"
    public var cleanupModelID: String = "qwen3-4b-instruct-q4km"
    public var cleanupEnabled: Bool = true
    public var language: String? = nil
    public var inputDeviceUID: String? = nil
    /// Per-category style, Wispr-style.
    public var styles: [AppCategory: WritingStyle] = [
        .personalMessage: .casual, .workMessage: .formal, .email: .formal,
        .code: .formal, .document: .formal, .other: .formal,
    ]
    public var playSounds: Bool = true
    public var saveHistory: Bool = true
    public var launchAtLogin: Bool = false
    public var showDictationBar: Bool = true
    public init() {}

    public init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        hotkey = try values.decode(HotkeyBinding.self, forKey: .hotkey)
        handsFreeHotkey = try values.decodeIfPresent(HotkeyBinding.self, forKey: .handsFreeHotkey)
        commandHotkey = try values.decodeIfPresent(HotkeyBinding.self, forKey: .commandHotkey)
        asrModelID = try values.decode(String.self, forKey: .asrModelID)
        cleanupModelID = try values.decode(String.self, forKey: .cleanupModelID)
        cleanupEnabled = try values.decode(Bool.self, forKey: .cleanupEnabled)
        language = try values.decodeIfPresent(String.self, forKey: .language)
        inputDeviceUID = try values.decodeIfPresent(String.self, forKey: .inputDeviceUID)
        styles = try values.decode([AppCategory: WritingStyle].self, forKey: .styles)
        playSounds = try values.decode(Bool.self, forKey: .playSounds)
        saveHistory = try values.decode(Bool.self, forKey: .saveHistory)
        launchAtLogin = try values.decode(Bool.self, forKey: .launchAtLogin)
        showDictationBar = try values.decodeIfPresent(Bool.self, forKey: .showDictationBar) ?? showDictationBar
    }

    package var shortcuts: HotkeyShortcuts {
        .init(dictation: hotkey, handsFree: handsFreeHotkey, command: commandHotkey)
    }
}
