import BlurtCore
import Foundation

extension String {
    func replacing(_ pattern: String, with template: String) -> String {
        replacingOccurrences(of: pattern, with: template, options: .regularExpression)
    }

    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

public struct RuleBasedCleaner: TextCleaner {
    public let descriptor = ModelDescriptor(id: "rule-based", kind: .llm, displayName: "Rule-based cleanup", sizeBytes: 0)
    public init() {}
    public var isReady: Bool { get async { true } }
    public func prepare(progress: @escaping @Sendable (Double) -> Void) async throws { progress(1) }
    public func clean(_ request: CleanupRequest) async throws -> CleanupResult {
        CleanupResult(text: fallback(request))
    }

    func fallback(_ request: CleanupRequest) -> String {
        if request.mode == .command { return request.context.selectedText ?? "" }
        if let snippet = snippet(in: request) { return snippet }
        let prepared = prePass(request)
        let text = request.context.category == .code ? prepared : corrected(prepared)
        return postPass(text, request: request)
    }

    func snippet(in request: CleanupRequest) -> String? {
        let trigger = request.rawTranscript.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
        return request.snippets.first {
            !$0.trigger.isEmpty && $0.trigger.caseInsensitiveCompare(trigger) == .orderedSame
        }?.expansion
    }

    public func prePass(_ request: CleanupRequest) -> String {
        guard request.mode == .dictation else { return request.rawTranscript.trimmed }
        var text = request.rawTranscript.trimmed
        if request.context.category != .code {
            text = text.replacing(#"(?i)\b(?:um+|uh+|er+)\b[,]?[ \t]*"#, with: "")
                .replacing(#"(?i)(?:^|,\s*)you know,\s*"#, with: " ")
                .replacing(#"(?i)(?:^|,\s*)like,\s*"#, with: " ")
                .replacing(#"(?i)\b(?!(?:had|that|very|really)\b)(\p{L}+)\s+\1\b(?:\s+\1\b)*"#, with: "$1")
                .replacing(#"(?i)\b(\p{L})-\s*\1"#, with: "$1")
        }
        for (spoken, written) in [
            ("new paragraph", "\n\n"), ("new line", "\n"),
            ("question mark", "?"), ("comma", ","), ("period", ".")
        ] {
            let pattern = #"(?i)\b"# + spoken + #"\b(?:[.]$)?"#
            if !written.hasPrefix("\n") {
                guard request.context.category != .code else { continue }
                text = text.replacing(#"(?:^|[ \t]+)"# + pattern + #"(?=\s|$)"#, with: written)
            } else {
                text = text.replacing(#"[ \t]*"# + pattern + #"[ \t]*"#, with: written)
            }
        }
        if request.context.category != .code {
            text = text.replacing(#"(?im)^.*\bscratch that[,. \t]*"#, with: "")
        }
        return applyDictionary(text, request: request).trimmingCharacters(in: .whitespaces)
    }

    private func applyDictionary(_ input: String, request: CleanupRequest) -> String {
        let forms = request.dictionary.flatMap { entry in entry.spokenForms.map { ($0, entry.written) } }
            .filter { !$0.0.trimmed.isEmpty }.sorted { $0.0.count > $1.0.count }
        return forms.reduce(input) { text, form in
            let pattern = #"(?i)(?<![\p{L}\p{N}_])"# + NSRegularExpression.escapedPattern(for: form.0)
                + #"(?![\p{L}\p{N}_])"#
            return text.replacing(pattern, with: NSRegularExpression.escapedTemplate(for: form.1))
        }
    }

    public func postPass(_ input: String, request: CleanupRequest) -> String {
        finish(input, request: request, addTerminalPeriod: true)
    }

    func finish(_ input: String, request: CleanupRequest, addTerminalPeriod: Bool) -> String {
        guard request.mode == .dictation else { return input.trimmed }
        var text = input.trimmingCharacters(in: .whitespaces)
        let before = request.context.textBeforeCursor ?? ""
        let continuation = !before.trimmed.isEmpty && before.last != "\n"
            && before.trimmed.last.map { !".?!:".contains($0) } == true
        if request.context.category != .code {
            text = text.replacing(#"[ \t]+"#, with: " ")
                .replacing(#" +([.,?!])"#, with: "$1")
                .replacing(#" +(?=\n)"#, with: "")
            if request.style == .veryCasual {
                text = text.lowercased()
                if text.hasSuffix(".") && !text.hasSuffix("...") { text.removeLast() }
            } else {
                text = text.replacing(#"\bi\b"#, with: "I")
                let pattern = continuation ? #"(?<=[.!?\n])\s*\p{Ll}"# : #"(?:^|(?<=[.!?\n])\s*)\p{Ll}"#
                if let regex = try? NSRegularExpression(pattern: pattern) {
                    let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
                    for match in matches.reversed() {
                        if let range = Range(match.range, in: text) {
                            text.replaceSubrange(range, with: text[range].uppercased())
                        }
                    }
                }
                if addTerminalPeriod, request.style == .formal,
                   let end = text.lastIndex(where: { !$0.isWhitespace }), text[end].isLetter || text[end].isNumber {
                    text.insert(".", at: text.index(after: end))
                }
            }
        }
        text = applyDictionary(text, request: request)
        for entry in request.dictionary where !entry.written.isEmpty {
            let pattern = #"(?i)(?<![\p{L}\p{N}_])"# + NSRegularExpression.escapedPattern(for: entry.written)
                + #"(?![\p{L}\p{N}_])"#
            text = text.replacing(pattern, with: NSRegularExpression.escapedTemplate(for: entry.written))
        }
        if !text.isEmpty, let last = before.last, !last.isWhitespace,
           let first = text.first, first.isLetter || first.isNumber, request.context.category != .code {
            text = " " + text
        }
        return text
    }

    func corrected(_ input: String) -> String {
        let pieces = input.components(separatedBy: "\n")
        return pieces.map { line in
            line.replacing(#"(?i)\b\p{L}+(?:[, ]+)no wait[, ]+"#, with: "")

        }.joined(separator: "\n")
    }
}
