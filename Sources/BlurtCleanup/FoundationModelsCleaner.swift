import BlurtCore
import Foundation
#if canImport(FoundationModels)
import FoundationModels

@available(macOS 26, *)
public struct FoundationModelsCleaner: TextCleaner {
    public let descriptor = CleanerCatalog.apple
    private let policy: CleanupPolicy

    public init(policy: CleanupPolicy = .init()) { self.policy = policy }

    public var isReady: Bool { get async { SystemLanguageModel.default.isAvailable } }

    public func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {
        guard await isReady else { throw BlurtError.modelNotReady(descriptor.id) }
        progress(1)
    }

    public func clean(_ request: CleanupRequest) async throws -> CleanupResult {
        let rules = RuleBasedCleaner()
        let fallback = rules.fallback(request)
        let prepared = rules.prePass(request)
        guard rules.snippet(in: request) == nil || request.mode == .command,
              !policy.shouldSkip(request, prepared: prepared), await isReady else {
            return CleanupResult(text: fallback)
        }
        let start = ProcessInfo.processInfo.systemUptime
        do {
            let session = LanguageModelSession(instructions: CleanupPrompt.system)
            let output = try await session.respond(to: CleanupPrompt.user(request, transcript: prepared),
                                                   options: GenerationOptions(sampling: .greedy))
            return CleanupResult(text: policy.guarded(output.content, prepared: prepared, request: request, fallback: fallback),
                                 inferenceSeconds: ProcessInfo.processInfo.systemUptime - start)
        } catch {
            try Task.checkCancellation()
            return CleanupResult(text: fallback, inferenceSeconds: ProcessInfo.processInfo.systemUptime - start)
        }
    }
}
#endif
