import BlurtASR
import BlurtCleanup
import BlurtCore

enum EngineRegistry {
    static func makeTranscriber(id: String) throws -> any Transcriber {
        if id == "mock" || id == "mock-asr" { return MockTranscriber() }
        return try ModelCatalog.makeTranscriber(id: id)
    }

    static func makeCleaner(id: String) throws -> any TextCleaner {
        if id == "mock" || id == "mock-llm" { return MockCleaner() }
        return CleanerCatalog.makeCleaner(id: id)
    }
}
