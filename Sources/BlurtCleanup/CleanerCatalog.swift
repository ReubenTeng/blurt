import BlurtCore
import Foundation

public enum CleanerCatalog {
    public static let defaultID = "qwen3-4b-instruct-q4km"
    static let smallerID = "qwen3-1.7b-q4km"
    static let apple = ModelDescriptor(id: "apple-foundation", kind: .llm, displayName: "Apple Foundation Models", sizeBytes: 0)
    public static let models = [
        ModelDescriptor(id: defaultID, kind: .llm, displayName: "Qwen3 4B Instruct 2507 Q4_K_M", sizeBytes: 2_497_281_120),
        ModelDescriptor(id: smallerID, kind: .llm, displayName: "Qwen3 1.7B Q4_K_M", sizeBytes: 1_107_409_472),
        apple, RuleBasedCleaner().descriptor
    ]

    static func artifact(id: String) -> (url: URL, sha256: String)? {
        let base = "https://huggingface.co/"
        switch id {
        case defaultID:
            return (URL(string: base + "unsloth/Qwen3-4B-Instruct-2507-GGUF/resolve/a06e946bb6b655725eafa393f4a9745d460374c9/Qwen3-4B-Instruct-2507-Q4_K_M.gguf")!,
                    "3605803b982cb64aead44f6c1b2ae36e3acdb41d8e46c8a94c6533bc4c67e597")
        case smallerID:
            return (URL(string: base + "unsloth/Qwen3-1.7B-GGUF/resolve/d7f544eead698dbd1f15126ef60b45a1e1933222/Qwen3-1.7B-Q4_K_M.gguf")!,
                    "b139949c5bd74937ad8ed8c8cf3d9ffb1e99c866c823204dc42c0d91fa181897")
        default:
            return nil
        }
    }

    public static func makeCleaner(id: String) -> any TextCleaner {
        if artifact(id: id) != nil { return LlamaCleaner(id: id) }
        #if canImport(FoundationModels)
        if #available(macOS 26, *), id == apple.id { return FoundationModelsCleaner() }
        #endif
        if id.lowercased().hasSuffix(".gguf") {
            return LlamaCleaner(localModel: URL(fileURLWithPath: (id as NSString).expandingTildeInPath))
        }
        return RuleBasedCleaner()
    }
}

public func makeCleaner(id: String) -> any TextCleaner {
    CleanerCatalog.makeCleaner(id: id)
}
