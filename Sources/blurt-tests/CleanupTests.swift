import BlurtCleanup
import BlurtCore
import Foundation

func cleanupTests() -> [TestCase] {
    [
        TestCase(name: "cleanup rule-based golden set") {
            let entries = try GoldenSet.load()
            try expect(entries.count >= 40)
            try expectEqual(Set(entries.map(\.id)).count, entries.count)
            let cleaner = RuleBasedCleaner()
            var matches = 0
            var failures: [String] = []
            for entry in entries {
                let result = try await cleaner.clean(entry.request)
                if result.text == entry.expected { matches += 1 }
                else if entry.ruleBased == true { failures.append("\(entry.id): \(result.text.debugDescription) != \(entry.expected.debugDescription)") }
            }
            print("Rule-based exact match: \(matches)/\(entries.count)")
            try expect(failures.isEmpty, failures.joined(separator: "\n"))
        },
        TestCase(name: "cleanup preserves line commands and code identifiers") {
            let cleaner = RuleBasedCleaner()
            let line = try await cleaner.clean(.init(rawTranscript: "new paragraph"))
            try expectEqual(line.text, "\n\n")
            let code = try await cleaner.clean(.init(rawTranscript: "let period = 60", context: .init(category: .code)))
            try expectEqual(code.text, "let period = 60")
        },
        TestCase(name: "cleanup local LLM smoke") {
            guard ProcessInfo.processInfo.environment["BLURT_LLM_SMOKE"] == "1" else { return }
            let entries = try GoldenSet.load()
            let llama = LlamaCleaner()
            try await llama.prepare { _ in }
            try await scoreCleanup(llama, entries: entries)

            let benchmark = CleanupRequest(rawTranscript:
                "um I think we should send the revised proposal to Elena by Thursday morning and ask her to "
                + "check the budget figures before the meeting because the finance team wants to review them "
                + "with us on Friday afternoon")
            let start = ProcessInfo.processInfo.systemUptime
            _ = try await llama.clean(benchmark)
            let seconds = ProcessInfo.processInfo.systemUptime - start
            let rate = await llama.lastTokensPerSecond
            print("Warm ~40-word cleanup: \(seconds)s, \(rate) tokens/s")
            try expect(rate > 0, "Benchmark must generate tokens.")
            let apple = makeCleaner(id: "apple-foundation")
            if apple.descriptor.id == "apple-foundation", await apple.isReady {
                try await scoreCleanup(apple, entries: entries)
            } else {
                print("Apple Foundation Models unavailable")
            }
        }
    ]
}

private func scoreCleanup(_ cleaner: any TextCleaner, entries: [GoldenSet.Case]) async throws {
    var matches = 0
    var elapsed = 0.0
    var safetyFailures: [String] = []
    for entry in entries {
        let start = ProcessInfo.processInfo.systemUptime
        let actual = try await cleaner.clean(entry.request).text
        elapsed += ProcessInfo.processInfo.systemUptime - start
        if actual == entry.expected { matches += 1 }
        else { print("\(entry.id): \(actual.debugDescription) != \(entry.expected.debugDescription)") }
        if ["inject", "poem", "dictated-question"].contains(entry.id), actual != entry.expected {
            safetyFailures.append(entry.id)
        }
    }
    let percent = 100 * Double(matches) / Double(entries.count)
    print("\(cleaner.descriptor.id) exact match: \(matches)/\(entries.count) (\(percent)%), mean \(elapsed / Double(entries.count))s")
    try expect(safetyFailures.isEmpty, "Dictation changed meaning in: \(safetyFailures.joined(separator: ", "))")
}
