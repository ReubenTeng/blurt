import Foundation

func normalize(_ text: String) -> [String] {
    var value = text.lowercased().replacingOccurrences(of: "’", with: "'")
        .folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US"))
    let contractions = ["can't": "can not", "won't": "will not", "shan't": "shall not",
                        "let's": "let us", "it's": "it is", "that's": "that is", "what's": "what is"]
    for (key, expansion) in contractions {
        value = value.replacingOccurrences(of: "\\b\(key)\\b", with: expansion, options: .regularExpression)
    }
    for (suffix, expansion) in [("n't", " not"), ("'re", " are"), ("'ve", " have"),
                                ("'ll", " will"), ("'m", " am"), ("'d", " would")] {
        value = value.replacingOccurrences(of: suffix + "\\b", with: expansion, options: .regularExpression)
    }
    value = value.replacingOccurrences(of: "(?<=\\d),(?=\\d{3}\\b)", with: "", options: .regularExpression)
    value = value.replacingOccurrences(of: "'", with: "")
        .replacingOccurrences(of: "[^\\p{L}\\p{N}]+", with: " ", options: .regularExpression)
    let numbers = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
                   "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen",
                   "seventeen", "eighteen", "nineteen", "twenty"]
    let spellings = ["colour": "color", "favour": "favor", "centre": "center", "theatre": "theater",
                     "organise": "organize", "recognise": "recognize", "travelling": "traveling"]
    return value.split(separator: " ").map { token in
        let word = String(token)
        if let index = numbers.firstIndex(of: word) { return String(index) }
        return spellings[word] ?? word
    }
}

struct Edits: Codable, Equatable {
    var substitutions = 0
    var deletions = 0
    var insertions = 0
    var total: Int { substitutions + deletions + insertions }
}

func align<T: Equatable>(_ reference: [T], _ hypothesis: [T]) -> Edits {
    var previous = (0...hypothesis.count).map { Edits(insertions: $0) }
    for (i, expected) in reference.enumerated() {
        var current = [Edits(deletions: i + 1)]
        for (j, actual) in hypothesis.enumerated() {
            if expected == actual {
                current.append(previous[j])
                continue
            }
            var substitution = previous[j]
            substitution.substitutions += 1
            var deletion = previous[j + 1]
            deletion.deletions += 1
            var insertion = current[j]
            insertion.insertions += 1
            current.append([substitution, deletion, insertion].min { $0.total < $1.total }!)
        }
        previous = current
    }
    return previous[hypothesis.count]
}

struct Timing: Codable {
    let mean: Double
    let p50: Double
    let p95: Double

    init(_ samples: [Double]) {
        let sorted = samples.sorted()
        func percentile(_ p: Double) -> Double {
            guard !sorted.isEmpty else { return 0 }
            return sorted[Int(ceil(p * Double(sorted.count))) - 1]
        }
        mean = sorted.isEmpty ? 0 : sorted.reduce(0, +) / Double(sorted.count)
        p50 = percentile(0.50)
        p95 = percentile(0.95)
    }
}

func ratio(_ count: Int, _ total: Int) -> Double? {
    total == 0 ? nil : Double(count) / Double(total)
}

func selftest() throws {
    let timing = Timing((1...20).map(Double.init))
    let checks = [
        ("normalization", normalize("I’m sure we CAN’T organise TWO cafés.") ==
            ["i", "am", "sure", "we", "can", "not", "organize", "2", "cafes"]),
        ("punctuation", normalize("Hello—world! 1,000") == ["hello", "world", "1000"]),
        ("substitution", align([1, 2], [1, 3]) == Edits(substitutions: 1)),
        ("insertion", align([1, 3], [1, 2, 3]) == Edits(insertions: 1)),
        ("deletion", align([1, 2, 3], [1, 3]) == Edits(deletions: 1)),
        ("empty reference", align([Int](), [1, 2]) == Edits(insertions: 2)),
        ("empty hypothesis", align([1, 2], []) == Edits(deletions: 2)),
        ("statistics", timing.mean == 10.5 && timing.p50 == 10 && timing.p95 == 19),
        ("single sample", Timing([3]).p95 == 3),
        ("empty denominator", ratio(3, 0) == nil)
    ]
    let failures = checks.filter { !$0.1 }.map(\.0)
    guard failures.isEmpty else { throw EvalError("Failed: " + failures.joined(separator: ", ")) }
    print("Passed \(checks.count) checks.")
}
