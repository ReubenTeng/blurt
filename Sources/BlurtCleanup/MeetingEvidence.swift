import BlurtCore
import Foundation

struct MeetingEvidence {
    struct Line {
        let time: Double
        let speaker: String
        let text: String

        var stamp: String {
            let seconds = time.isFinite ? Int(min(359_999, max(0, time))) : 0
            return String(format: "[%02d:%02d]", seconds / 60, seconds % 60)
        }

        var rendered: String { "\(stamp) \(speaker): \(text)" }
    }

    struct Quote: Codable {
        let line: Int
        let quote: String
    }

    struct Action: Codable {
        let evidence: Quote
        let owner: String?
        let due: String?
    }

    let lines: [Line]

    init(_ request: MeetingSummaryRequest) {
        lines = request.transcript.segments.enumerated()
            .filter { $0.element.isFinal && !$0.element.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted {
                let a = $0.element.start.isFinite ? $0.element.start : 0
                let b = $1.element.start.isFinite ? $1.element.start : 0
                return a == b ? $0.offset < $1.offset : a < b
            }
            .flatMap { entry -> [Line] in
                let segment = entry.element
                // Bound each row even when an importer supplies one very large segment.
                var remaining = segment.text[...]
                var rows: [Line] = []
                while !remaining.isEmpty {
                    let prefix = remaining.prefix(1200)
                    let end = prefix.endIndex == remaining.endIndex ? prefix.endIndex :
                        (prefix.lastIndex(where: \.isWhitespace).flatMap { $0 == prefix.startIndex ? nil : $0 } ?? prefix.endIndex)
                    let text = remaining[..<end].split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    if !text.isEmpty {
                        rows.append(Line(time: segment.start, speaker: request.speakerNames[segment.speaker] ?? segment.speaker,
                                         text: text))
                    }
                    remaining = remaining[end...].drop(while: \.isWhitespace)
                }
                return rows
            }
    }

    func render(_ indices: [Int]) -> String {
        indices.map { "\($0 + 1) \(lines[$0].rendered)" }.joined(separator: "\n")
    }

    func source(_ quote: Quote, allowed: Set<Int>) -> Line? {
        guard quote.line > 0, allowed.contains(quote.line - 1), lines.indices.contains(quote.line - 1),
              !quote.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              lines[quote.line - 1].text.contains(quote.quote) else { return nil }
        return lines[quote.line - 1]
    }

    func validate(_ action: Action, allowed: Set<Int>) -> ActionItem? {
        guard let line = source(action.evidence, allowed: allowed) else { return nil }
        let quote = action.evidence.quote
        let owner = action.owner.flatMap { name in
            (name == line.speaker || quote.localizedStandardContains(name)) && !name.isEmpty ? name : nil
        }
        let due = action.due.flatMap { !$0.isEmpty && quote.localizedStandardContains($0) ? $0 : nil }
        return ActionItem(owner: owner, text: quote, due: due)
    }

    static func terms(_ text: String) -> Set<String> {
        let stop: Set<String> = ["about", "what", "when", "where", "which", "with", "were", "does", "that", "have", "from", "they", "said", "say", "the", "did", "was", "who", "and", "for"]
        return Set(text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init).filter { $0.count > 2 && !stop.contains($0) })
    }

    func ranked(for question: String) -> [Int] {
        let query = Self.terms(question)
        let matches = lines.map { Self.terms($0.speaker + " " + $0.text).intersection(query) }
        var frequency: [String: Int] = [:]
        for terms in matches {
            for term in terms { frequency[term, default: 0] += 1 }
        }
        return matches.enumerated().compactMap { index, terms -> (Int, Double)? in
            guard !terms.isEmpty else { return nil }
            let score = terms.sorted().reduce(0.0) { $0 + log1p(Double(lines.count) / Double(frequency[$1, default: 1])) }
            return (index, score)
        }.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }.map(\.0)
    }
}
