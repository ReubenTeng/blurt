import BlurtCore

enum EngineRegistry {
    static func makeTranscriber(id: String) throws -> any Transcriber {
        if id == "mock" || id == "mock-asr" { return MockTranscriber() }
        // INTEGRATION: Resolve other IDs with ModelCatalog.makeTranscriber(id:).
        throw EvalError("Unknown ASR engine '\(id)'. Available: mock")
    }

    static func makeCleaner(id: String) throws -> any TextCleaner {
        if id == "mock" || id == "mock-llm" { return MockCleaner() }
        // INTEGRATION: Resolve other IDs with CleanerCatalog.makeCleaner(id:).
        throw EvalError("Unknown cleaner '\(id)'. Available: mock")
    }
}
