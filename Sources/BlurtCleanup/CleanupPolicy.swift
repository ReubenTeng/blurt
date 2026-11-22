import BlurtCore
import Foundation

public struct CleanupPolicy: Sendable {
    public var skipSimpleUtterances: Bool
    public init(skipSimpleUtterances: Bool = true) {
        self.skipSimpleUtterances = skipSimpleUtterances
    }

    /// Spoken self-corrections and restarts. ASR engines like Parakeet emit punctuated text, so these must
    /// force the LLM even when the transcript already "looks" clean.
    static let correctionPattern = #"(?i)\b(?:no wait|wait no|scratch that|i mean|make that|or rather|never ?mind|let me rephrase)\b|[,.;!?—–]\s*(?:actually|sorry|rather|correction|instead|no(?=\s*,))\b"#

    static func hasCorrection(_ text: String) -> Bool {
        text.range(of: correctionPattern, options: .regularExpression) != nil
    }

    func shouldSkip(_ request: CleanupRequest, prepared: String) -> Bool {
        if request.mode == .command { return (request.context.selectedText ?? "").trimmed.isEmpty || prepared.isEmpty }
        if prepared.trimmed.isEmpty || prepared.first?.isNewline == true || prepared.last?.isNewline == true
            || request.context.category == .code { return true }
        if prepared.contains("\n") && request.rawTranscript.range(of: #"(?i)\bnew (?:line|paragraph)\b"#, options: .regularExpression) != nil { return true }
        guard skipSimpleUtterances else { return false }
        let raw = request.rawTranscript.trimmed
        if Self.hasCorrection(raw)
            || raw.range(of: #"(?i)\b(first|second|dear|bullet|number one)\b"#, options: .regularExpression) != nil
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
        let correcting = Self.hasCorrection(prepared)
        if correcting {
            // Corrections can remove words, but the retained words must stay in order.
            var remaining = source[...]
            for word in output {
                guard let index = remaining.firstIndex(of: word) else { return fallback }
                remaining = remaining.suffix(from: remaining.index(after: index))
            }
            guard !output.isEmpty else { return fallback }
        } else {
            // Compare numbering to the spoken list markers before checking word preservation.
            let listMarkers = #"(?im)^\s*[1-9][0-9]*\.\s+"#
            let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth"]
            var formatted = value
            if let regex = try? NSRegularExpression(pattern: listMarkers) {
                for match in regex.matches(in: value, range: NSRange(value.startIndex..., in: value)).reversed() {
                    guard let range = Range(match.range, in: value),
                          let number = Int(value[range].filter(\.isNumber)),
                          ordinals.indices.contains(number - 1) else { continue }
                    formatted.replaceSubrange(range, with: ordinals[number - 1] + " ")
                }
            }
            guard Self.words(formatted) == source else { return fallback }
        }
        return RuleBasedCleaner().finish(value, request: request, addTerminalPeriod: !value.contains("\n"))
    }

    private static func words(_ text: String) -> [String] {
        let canonical = text.lowercased().replacingOccurrences(of: "’", with: "'")
        // Keep punctuation inside numbers so a time or amount cannot lose its format.
        let token = /[$]?[0-9]+(?:[.,:][0-9]+)*|[\p{L}\p{N}]+(?:'[\p{L}\p{N}]+)*/
        return canonical.matches(of: token).map { String($0.output) }
    }
}
