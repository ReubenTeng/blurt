import BlurtCore
import Foundation

public enum SummarizerCatalog {
    public static let defaultID = "qwen3-8b-q4km"
    public static let models = [
        ModelDescriptor(id: defaultID, kind: .llm, displayName: "Qwen3 8B Q4_K_M", sizeBytes: 5_027_783_488),
        CleanerCatalog.models[0]
    ]

    static func artifact(id: String) -> (url: URL, sha256: String)? {
        if id == CleanerCatalog.defaultID { return CleanerCatalog.artifact(id: id) }
        guard id == defaultID else { return nil }
        return (
            URL(string: "https://huggingface.co/Qwen/Qwen3-8B-GGUF/resolve/7c41481f57cb95916b40956ab2f0b139b296d974/Qwen3-8B-Q4_K_M.gguf")!,
            "d98cdcbd03e17ce47681435b5150e34c1417f50b5c0019dd560e4882c5745785"
        )
    }

    public static func makeSummarizer(id: String = defaultID) throws -> LlamaMeetingSummarizer {
        guard let descriptor = models.first(where: { $0.id == id }) else { throw BlurtError.modelNotReady(id) }
        return LlamaMeetingSummarizer(descriptor: descriptor)
    }
}
