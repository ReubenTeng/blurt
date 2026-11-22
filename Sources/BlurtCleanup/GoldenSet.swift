import BlurtCore
import Foundation

public enum GoldenSet {
    public struct Case: Decodable, Sendable, Identifiable {
        public struct Context: Decodable, Sendable {
            public let category: AppCategory
            public let textBeforeCursor: String?
            public let selectedText: String?
        }

        public struct Word: Decodable, Sendable {
            public let written: String
            public let spokenForms: [String]
        }

        public struct Shortcut: Decodable, Sendable {
            public let trigger: String
            public let expansion: String
        }

        public enum Mode: String, Decodable, Sendable { case dictation, command }

        public let id: String
        public let raw: String
        public let context: Context
        public let style: WritingStyle
        public let mode: Mode
        public let dictionary: [Word]?
        public let snippets: [Shortcut]?
        public let expected: String
        public let ruleBased: Bool?

        public var request: CleanupRequest {
            CleanupRequest(rawTranscript: raw, mode: mode == .command ? .command : .dictation, style: style,
                           context: .init(category: context.category, textBeforeCursor: context.textBeforeCursor,
                                          selectedText: context.selectedText),
                           dictionary: (dictionary ?? []).map { DictionaryEntry(written: $0.written, spokenForms: $0.spokenForms) },
                           snippets: (snippets ?? []).map { Snippet(trigger: $0.trigger, expansion: $0.expansion) })
        }
    }

    public static func load() throws -> [Case] {
        guard let url = Bundle.module.url(forResource: "golden", withExtension: "json") else {
            throw BlurtError.other("Missing cleanup golden set.")
        }
        return try JSONDecoder().decode([Case].self, from: Data(contentsOf: url))
    }
}
