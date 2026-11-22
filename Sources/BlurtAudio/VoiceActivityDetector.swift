import BlurtCore

/// Process short mono frames of approximately 10 ms at 16 kHz.
public struct VoiceActivityDetector: Sendable {
    public private(set) var isActive = false
    private var noiseFloor: Float = 0.003
    private var quietSamples = 0
    private var loudSamples = 0

    public init() {}

    @discardableResult
    public mutating func process(_ samples: [Float]) -> Bool {
        update(rms: rmsLevel(samples), sampleCount: samples.count)
    }

    @discardableResult
    mutating func update(rms: Float, sampleCount: Int) -> Bool {
        guard sampleCount > 0 else { return false }
        let threshold = max(isActive ? 0.008 : 0.012, noiseFloor * (isActive ? 2 : 3))
        let hasVoice = rms >= threshold
        if hasVoice {
            loudSamples = min(320, loudSamples + sampleCount)
            quietSamples = 0
            if loudSamples >= 320 { isActive = true }
        } else {
            loudSamples = 0
            quietSamples = min(3_200, quietSamples + sampleCount)
            if quietSamples >= 3_200 { isActive = false }
            if !isActive {
                noiseFloor = max(0.001, noiseFloor * 0.95 + rms * 0.05)
            }
        }
        return hasVoice
    }
}

func rmsLevel(_ samples: some Collection<Float>) -> Float {
    guard !samples.isEmpty else { return 0 }
    return (samples.reduce(Float.zero) { sum, sample in sum + sample * sample } / Float(samples.count))
        .squareRoot()
}

package struct Utterance {
    package init() {}

    private(set) var samples: [Float] = []
    private(set) var speechIsActive = false
    private var vad = VoiceActivityDetector()
    private var firstSpeech: Int?
    private var lastSpeech: Int?
    private var candidateStart: Int?
    private var analyzed = 0

    package mutating func append(_ input: UnsafeBufferPointer<Float>, speechChanged: (Bool) -> Void) {
        samples.append(contentsOf: input)
        while samples.count - analyzed >= 160 {
            analyze(through: analyzed + 160, speechChanged: speechChanged)
        }
    }

    package mutating func finish() -> AudioBuffer {
        if analyzed < samples.count {
            analyze(through: samples.count, speechChanged: { _ in })
        }
        guard let firstSpeech, let lastSpeech else { return .empty }
        let start = max(0, firstSpeech - 2_400)
        let end = min(samples.count, lastSpeech + 2_400)
        return AudioBuffer(samples: Array(samples[start..<end]))
    }

    private mutating func analyze(through end: Int, speechChanged: (Bool) -> Void) {
        let voiced = vad.update(rms: rmsLevel(samples[analyzed..<end]), sampleCount: end - analyzed)
        if voiced {
            if candidateStart == nil { candidateStart = analyzed }
            if vad.isActive {
                if firstSpeech == nil { firstSpeech = candidateStart }
                lastSpeech = end
            }
        } else {
            candidateStart = nil
        }
        analyzed = end
        if speechIsActive != vad.isActive {
            speechIsActive = vad.isActive
            speechChanged(speechIsActive)
        }
    }
}
