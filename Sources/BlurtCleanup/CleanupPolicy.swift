import BlurtCore
import Foundation

public struct CleanupPolicy: Sendable {
    public var skipSimpleUtterances: Bool
    public init(skipSimpleUtterances: Bool = true) {
        self.skipSimpleUtterances = skipSimpleUtterances
    }

    func shouldSkip(_ request: CleanupRequest, prepared: String) -> Bool {
        if request.mode == .command { return (request.context.selectedText ?? "").trimmed.isEmpty || prepared.isEmpty }
        if prepared.trimmed.isEmpty || prepared.first?.isNewline == true || prepared.last?.isNewline == true
            || request.context.category == .code { return true }
        if prepared.contains("\n") && request.rawTranscript.range(of: #"(?i)\bnew (?:line|paragraph)\b"#, options: .regularExpression) != nil { return true }
        guard skipSimpleUtterances else { return false }
        let raw = request.rawTranscript.trimmed
        if raw.range(of: #"(?i)\b(no wait|scratch that|first|second|dear)\b"#, options: .regularExpression) != nil
            || request.context.category == .email { return false }
        return Self.words(prepared).count <= 5 || (raw == prepared && raw.count <= 160
            && raw.first?.isUppercase == true && raw.last.map { ".!?".contains($0) } == true)
    }

    func guarded(_ generated: String, prepared: String, request: CleanupRequest, fallback: String) -> String {
        let preamble = #"(?i)^(?:here(?: is|'s) the (?:cleaned|corrected|rewritten) (?:text|transcript):|cleaned text:)\s*"#
        var value = generated.trimmed
        if request.mode == .command || prepared.range(of: preamble, options: .regularExpression) == nil {
            value = value.replacing(preamble, with: "")
        }
        if !prepared.hasPrefix("\"") && !prepared.hasPrefix("“") {
            value = value.replacing(#"^["“]([\s\S]*)["”]$"#, with: "$1")
        }
        value = value.trimmed
        guard !value.isEmpty, !value.contains("<think>"), !value.contains("</think>") else { return fallback }
        if request.mode == .command { return value }
        if prepared.trimmed.hasSuffix("?") && !value.hasSuffix("?") { return fallback }
        let source = Self.words(prepared)
        let output = Self.words(value)
        var counts: [String: Int] = [:]
        for word in source { counts[word, default: 0] += 1 }
        var shared = 0
        for word in output where counts[word, default: 0] > 0 {
            shared += 1
            counts[word, default: 0] -= 1
        }
        let baseline = Self.words(fallback).count
        guard !output.isEmpty, output.count <= source.count + max(2, source.count / 2),
              output.count * 2 >= baseline, shared * 4 >= output.count * 3,
              shared * 3 >= baseline * 2 else { return fallback }
        if value.range(of: #"(?i)^(?:sure[,!]|certainly[,!]|of course[,!]|as an ai\b)"#, options: .regularExpression) != nil,
           prepared.range(of: #"(?i)^(?:sure|certainly|of course|as an ai)\b"#, options: .regularExpression) == nil {
            return fallback
        }
        return RuleBasedCleaner().finish(value, request: request, addTerminalPeriod: !value.contains("\n"))
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}
