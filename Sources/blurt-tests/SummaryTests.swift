import BlurtCleanup
import BlurtCore
import Foundation

func summaryTests() -> [TestCase] {
    [
        TestCase(name: "summary fixture coverage") {
            let fixtures = try MeetingGoldenSet.load()
            try expectEqual(fixtures.count, 6)
            try expect(fixtures.contains { $0.multiChunk && $0.minutes == 120 })
            try expect(fixtures.allSatisfy { !$0.actions.isEmpty && !$0.forbidden.isEmpty })
        },
        TestCase(name: "summary preserves notes without a transcript") {
            let model = try SummarizerCatalog.makeSummarizer()
            let request = MeetingSummaryRequest(title: "Test", transcript: .init(segments: [], duration: 0),
                                                userNotes: "- My reminder\n\n  keep this verbatim")
            let result = try await model.summarize(request) { _ in }
            try expectEqual(result.enhancedNotes, request.userNotes)
            try expectEqual(result.title, "Test")
            try expectEqual(result.actionItems, [])
            try expectEqual(try await model.answer(question: "Pricing?", about: request), "Not discussed.")
            try expectEqual(await model.isReady, false)
        },
        TestCase(name: "summary cites transcript and unloads") {
            guard ProcessInfo.processInfo.environment["BLURT_SUMMARY_SMOKE"] == "1" else { return }
            let model = try SummarizerCatalog.makeSummarizer()
            let fixture = try MeetingGoldenSet.load().first { $0.id == "sales" }!
            let answer = try await model.answer(question: "How long is audit retention?", about: fixture.request)
            try expect(answer.contains("[10:15]") && answer.contains("90 days"), answer)
            await model.unload()
            try expectEqual(await model.isReady, false)
        }
    ]
}
