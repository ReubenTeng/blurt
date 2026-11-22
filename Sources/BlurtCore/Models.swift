import Foundation

public enum ModelKind: String, Sendable, Codable {
    case asr, llm, vad
}

public struct ModelDescriptor: Sendable, Hashable, Codable, Identifiable {
    /// Stable id, e.g. "parakeet-tdt-0.6b-v3", "whisper-large-v3-turbo", "qwen3-4b-instruct-q4km", "apple-foundation".
    public var id: String
    public var kind: ModelKind
    public var displayName: String
    /// Approximate on-disk size in bytes (0 for system models).
    public var sizeBytes: Int64
    /// Languages supported (BCP-47), empty = many/auto.
    public var languages: [String]
    public init(id: String, kind: ModelKind, displayName: String, sizeBytes: Int64, languages: [String] = []) {
        self.id = id
        self.kind = kind
        self.displayName = displayName
        self.sizeBytes = sizeBytes
        self.languages = languages
    }
}

public enum BlurtPaths {
    /// ~/Library/Application Support/Blurt
    public static var appSupport: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Blurt", isDirectory: true)
    }
    /// All downloaded model weights live under here, one folder per ModelDescriptor.id.
    public static var models: URL { appSupport.appendingPathComponent("Models", isDirectory: true) }
    public static func model(_ id: String) -> URL { models.appendingPathComponent(id, isDirectory: true) }
    public static var historyDatabase: URL { appSupport.appendingPathComponent("history.sqlite") }
}

public enum BlurtError: Error, Sendable, Equatable {
    case permissionDenied(Permission)
    case modelNotReady(String)
    case modelDownloadFailed(String)
    case noAudio
    case insertionFailed(String)
    case cancelled
    case other(String)
}
