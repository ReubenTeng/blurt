import BlurtCore
import Foundation

actor DemoMeetingSession: MeetingSession {
    private var continuation: AsyncStream<MeetingEvent>.Continuation?
    private var worker: Task<Void, Never>?
    private var segments: [TranscriptSegment] = []
    private var partial: TranscriptSegment?
    private var ticks = 0
    private var paused = false
    private var systemAudio = true

    private let script = [
        ("Me", "Let's review the release. Can we keep Thursday for the pilot?"),
        ("Speaker 1", "Thursday works. I'll send the pilot checklist by Wednesday."),
        ("Speaker 2", "I can confirm the support schedule. Do we have a fallback if sign-ups spike?"),
        ("Me", "Let's cap the pilot at twenty people and review feedback on Friday.")
    ]

    func start(options: MeetingCaptureOptions) -> AsyncStream<MeetingEvent> {
        cancel()
        segments = []
        partial = nil
        ticks = 0
        paused = false
        systemAudio = options.captureSystemAudio
        let (stream, continuation) = AsyncStream<MeetingEvent>.makeStream()
        self.continuation = continuation
        continuation.yield(.warning("Demo meeting. Blurt uses sample speech and does not record audio."))
        worker = Task {
            while !Task.isCancelled {
                tick()
                do { try await Task.sleep(for: .milliseconds(67)) } catch { return }
            }
        }
        return stream
    }

    private func tick() {
        guard !paused else { return }
        let line = ticks / 45
        let frame = ticks % 45
        ticks += 1
        let entry = line < script.count && (systemAudio || script[line].0 == "Me") ? script[line] : nil
        let source: MeetingAudioSource = entry?.0 == "Me" ? .microphone : .system
        for meter in MeetingAudioSource.allCases {
            let level: Float = entry != nil && meter == source ? Float.random(in: 0.15...0.75) : 0
            continuation?.yield(.level(meter, level))
        }
        guard let (speaker, text) = entry, frame == 0 || frame == 30 else { return }
        let segment = TranscriptSegment(id: partial?.id ?? UUID(), start: Double(line) * 3,
                                        end: Double(ticks) * 0.067, source: source, speaker: speaker,
                                        text: frame == 0 ? String(text.prefix(24)) : text, isFinal: frame != 0)
        if segment.isFinal {
            segments.append(segment)
            partial = nil
        } else {
            partial = segment
        }
        continuation?.yield(.segment(segment))
    }

    func pause() { paused = true }
    func resume() { paused = false }

    func stop() -> MeetingTranscript {
        if var partial {
            partial.isFinal = true
            segments.append(partial)
        }
        cancel()
        return .init(segments: segments, duration: Double(ticks) * 0.067)
    }

    func cancel() {
        worker?.cancel()
        worker = nil
        continuation?.finish()
        continuation = nil
    }
}

final class DemoMeetingDetector: MeetingDetector {
    func start() -> AsyncStream<MeetingDetectionEvent> {
        AsyncStream { continuation in
            if CommandLine.arguments.contains("--demo-meeting-detection") {
                continuation.yield(.started(appName: "Zoom", bundleID: "us.zoom.xos"))
            }
            continuation.finish()
        }
    }

    func stop() {}
}
