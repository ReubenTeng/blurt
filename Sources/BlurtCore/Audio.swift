import Foundation

/// Mono Float32 PCM. All pipeline audio is 16 kHz mono unless stated otherwise.
public struct AudioBuffer: Sendable, Equatable {
    public static let standardSampleRate: Double = 16_000

    public var samples: [Float]
    public var sampleRate: Double

    public init(samples: [Float], sampleRate: Double = AudioBuffer.standardSampleRate) {
        self.samples = samples
        self.sampleRate = sampleRate
    }

    public var duration: TimeInterval { sampleRate > 0 ? Double(samples.count) / sampleRate : 0 }
    public static let empty = AudioBuffer(samples: [])
}

/// Events emitted while recording.
public enum AudioEvent: Sendable {
    /// Normalised input level 0...1 for HUD waveform (~30 Hz).
    case level(Float)
    /// A new chunk of 16 kHz mono audio (for streaming ASR). Chunks are contiguous.
    case chunk(AudioBuffer)
    /// Voice-activity change from the VAD.
    case speech(isActive: Bool)
}

public protocol AudioRecorder: AnyObject, Sendable {
    /// Begins capture from the selected input device. Must return in < 50 ms when warm.
    /// The returned stream finishes when `stop()` or `cancel()` is called.
    func start() async throws -> AsyncStream<AudioEvent>
    /// Stops capture and returns the full utterance (16 kHz mono), with leading/trailing silence trimmed.
    func stop() async -> AudioBuffer
    /// Stops capture and discards audio.
    func cancel() async
    /// Pre-warms the audio engine so `start()` is instant. Idempotent.
    func prewarm() async throws
}

public struct AudioInputDevice: Sendable, Hashable, Identifiable {
    public var id: String   // CoreAudio device UID
    public var name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}
