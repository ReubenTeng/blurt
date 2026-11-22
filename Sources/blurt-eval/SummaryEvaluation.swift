import BlurtCleanup
import Darwin
import Foundation

func evaluateSummaries(id: String, fixtureID: String?) async throws {
    let summarizer = try SummarizerCatalog.makeSummarizer(id: id)
    let fixtures = try MeetingGoldenSet.load().filter { fixtureID == nil || $0.id == fixtureID }
    guard !fixtures.isEmpty else { throw EvalError("Unknown meeting fixture") }
    let start = ProcessInfo.processInfo.systemUptime
    try await summarizer.prepare { _ in }
    print(String(format: "%@ prepared in %.2f s", id, ProcessInfo.processInfo.systemUptime - start))
    defer { fflush(nil) }

    for fixture in fixtures {
        let result = try await summarizer.summarize(fixture.request) { _ in }
        let narrative = ([result.overview, result.enhancedNotes] + result.decisions + result.openQuestions)
            .joined(separator: "\n")
        let all = narrative + "\n" + result.actionItems.map(\.text).joined(separator: "\n")
        let noteLines = fixture.notes.split(separator: "\n").map(String.init)

        let missingFacts = fixture.facts.filter { !narrative.localizedStandardContains($0) }
        let forbidden = fixture.forbidden.filter { all.localizedStandardContains($0) }
        let missingNotes = noteLines.filter { !result.enhancedNotes.components(separatedBy: .newlines).contains($0) }
        let missedActions = fixture.actions.filter { expected in
            !result.actionItems.contains {
                expected.owner == $0.owner && $0.text.localizedStandardContains(expected.phrase)
            }
        }
        let extraActions = result.actionItems.filter { item in
            !fixture.actions.contains { $0.owner == item.owner && item.text.localizedStandardContains($0.phrase) }
        }
        let chunks = await summarizer.lastChunkCount
        let rate = await summarizer.lastTokensPerSecond
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        print(String(format: "%@ (%d min, %d chunks): %.2f s, %.1f tok/s (last pass), %.2f GiB peak RSS",
                     fixture.id, fixture.minutes, chunks, result.generationSeconds, rate,
                     Double(usage.ru_maxrss) / 1_073_741_824))
        print("  Facts \(fixture.facts.count - missingFacts.count)/\(fixture.facts.count)  "
              + "Actions \(fixture.actions.count - missedActions.count)/\(fixture.actions.count)  "
              + "Notes \(noteLines.count - missingNotes.count)/\(noteLines.count)  "
              + "Unexpected actions \(extraActions.count)  Forbidden mentions \(forbidden.count)")
        if !missingFacts.isEmpty { print("  Missing facts: \(missingFacts)") }
        if !missedActions.isEmpty { print("  Missing actions: \(missedActions.map(\.phrase))") }
        if !extraActions.isEmpty { print("  Unexpected actions: \(extraActions)") }
        if !forbidden.isEmpty { print("  Forbidden mentions: \(forbidden)") }
        fflush(nil)
        if fixture.multiChunk && chunks < 2 { throw EvalError("Long fixture did not exercise map-reduce") }
    }
    await summarizer.unload()
}
