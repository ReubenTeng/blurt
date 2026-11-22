import BlurtCore
import Foundation

public enum ModelCatalog {
    public static let parakeet = ModelDescriptor(
        id: "parakeet-tdt-0.6b-v3", kind: .asr, displayName: "Parakeet TDT 0.6B v3",
        sizeBytes: 483_000_000,
        languages: ["bg", "hr", "cs", "da", "nl", "en", "et", "fi", "fr", "de", "el", "hu", "it",
                    "lv", "lt", "mt", "pl", "pt", "ro", "ru", "sk", "sl", "es", "sv", "uk"]
    )
    public static let whisper = ModelDescriptor(
        id: "whisper-large-v3-turbo", kind: .asr, displayName: "Whisper Large v3 Turbo",
        sizeBytes: 1_053_000_000
    )
    public static let descriptors = [parakeet, whisper]

    public static func makeTranscriber(id: String) throws -> any Transcriber {
        switch id {
        case parakeet.id: ParakeetTranscriber()
        case whisper.id: WhisperKitTranscriber()
        default: throw BlurtError.other("Unknown speech model: \(id)")
        }
    }
}

func validateSampleRate(_ audio: AudioBuffer) throws {
    guard audio.sampleRate == AudioBuffer.standardSampleRate else {
        throw BlurtError.other("Speech recognition requires 16 kHz audio.")
    }
}

func languageCode(_ language: String?) -> String? {
    language?.lowercased().split(separator: "-").first.map(String.init)
}
