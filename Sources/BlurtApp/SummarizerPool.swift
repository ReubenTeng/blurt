import BlurtCleanup
import BlurtCore
import Foundation

/// Reuses one loaded meeting summarizer (the 8B model is ~5 GB) across summaries and Q&A,
/// swaps it when the model setting changes, and frees it after 10 idle minutes (never mid-generation).
@MainActor
final class SummarizerPool {
    static let shared = SummarizerPool()

    private var current: (id: String, summarizer: LlamaMeetingSummarizer)?
    private var activeCalls = 0
    private var idleUnload: Task<Void, Never>?
    private let idleTimeout: Duration = .seconds(600)

    func summarizer(id: String) -> any MeetingSummarizer {
        if current?.id != id {
            if let previous = current?.summarizer { Task { await previous.unload() } }
            current = (try? SummarizerCatalog.makeSummarizer(id: id))
                .map { (id, $0) } ?? (try? SummarizerCatalog.makeSummarizer()).map { (SummarizerCatalog.defaultID, $0) }
        }
        guard let summarizer = current?.summarizer else { return MockMeetingSummarizer() }
        return PooledSummarizer(base: summarizer, pool: self)
    }

    fileprivate func begin() {
        activeCalls += 1
        idleUnload?.cancel()
    }

    fileprivate func end() {
        activeCalls -= 1
        guard activeCalls == 0 else { return }
        idleUnload = Task { [weak self, idleTimeout] in
            try? await Task.sleep(for: idleTimeout)
            guard !Task.isCancelled, let self, self.activeCalls == 0, let summarizer = self.current?.summarizer else { return }
            await summarizer.unload()
        }
    }
}

/// Tracks in-flight calls so the pool never unloads a model that's generating.
private struct PooledSummarizer: MeetingSummarizer {
    let base: LlamaMeetingSummarizer
    let pool: SummarizerPool

    var descriptor: ModelDescriptor { base.descriptor }
    var isReady: Bool { get async { await base.isReady } }

    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {
        try await tracked { try await base.prepare(progress: progress) }
    }

    func summarize(_ request: MeetingSummaryRequest,
                   progress: @escaping @Sendable (Double) -> Void) async throws -> MeetingSummary {
        try await tracked { try await base.summarize(request, progress: progress) }
    }

    func answer(question: String, about request: MeetingSummaryRequest) async throws -> String {
        try await tracked { try await base.answer(question: question, about: request) }
    }

    private func tracked<T: Sendable>(_ work: () async throws -> T) async throws -> T {
        await pool.begin()
        do {
            let value = try await work()
            await pool.end()
            return value
        } catch {
            await pool.end()
            throw error
        }
    }
}
