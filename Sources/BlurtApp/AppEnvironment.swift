import AppKit
import AVFoundation
import ApplicationServices
import BlurtASR
import BlurtAudio
import BlurtCleanup
import BlurtCore
import BlurtMeetings
import BlurtSystem

struct AppEnvironment {
    var recorder: any AudioRecorder
    var transcriber: any Transcriber
    var cleaner: any TextCleaner
    var hotkeys: any HotkeyMonitor
    var context: any ContextProvider
    var inserter: any TextInserter
    var permissions: any PermissionChecker
    var configuredSettings: BlurtSettings?
    var makeMeetingSession: @MainActor () -> any MeetingSession = { DemoMeetingSession() }
    // INTEGRATION: Build LlamaMeetingSummarizer with the selected model ID.
    var makeMeetingSummarizer: @MainActor (String) -> any MeetingSummarizer = { _ in MockMeetingSummarizer() }
    var meetingDetector: any MeetingDetector = DemoMeetingDetector()
    var requestSystemAudioPermission: @MainActor () async -> Bool = { true }
    var devices: [AudioInputDevice] = []

    static var mock: Self {
        Self(recorder: DemoRecorder(), transcriber: MockTranscriber(fixed: "This is a sample dictation."),
             cleaner: MockCleaner(), hotkeys: DemoHotkeys(), context: DemoContext(),
             inserter: DemoInserter(), permissions: AppPermissions(),
             devices: AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio,
                                                       position: .unspecified).devices.map {
                 AudioInputDevice(id: $0.uniqueID, name: $0.localizedName)
             })
    }

    static func live(settings: BlurtSettings) -> Self {
        Self(recorder: MicrophoneRecorder(deviceUID: settings.inputDeviceUID),
             transcriber: transcriber(for: settings),
             cleaner: CleanerCatalog.makeCleaner(id: cleanerID(for: settings)),
             hotkeys: EventTapHotkeyMonitor(),
             context: AXContextProvider(),
             inserter: SmartTextInserter(),
             permissions: SystemPermissionChecker(),
             configuredSettings: settings,
             // Separate Parakeet instance so meeting transcription never queues ahead of a dictation.
             makeMeetingSession: { LiveMeetingSession() },
             // INTEGRATION: Build LlamaMeetingSummarizer with the selected model ID (WS7b).
             meetingDetector: AppMeetingDetector(),
             requestSystemAudioPermission: {
                 (try? await SystemAudioPermission.request()) == .captureStarted
             },
             devices: AudioDevices.inputDevices())
    }

    static func transcriber(for settings: BlurtSettings) -> any Transcriber {
        (try? ModelCatalog.makeTranscriber(id: settings.asrModelID)) ?? ParakeetTranscriber()
    }

    static func cleanerID(for settings: BlurtSettings) -> String {
        settings.cleanupEnabled ? settings.cleanupModelID : "rule-based"
    }

    mutating func apply(_ settings: BlurtSettings) -> (modelsChanged: Bool, inputChanged: Bool) {
        guard let previous = configuredSettings else { return (false, false) }
        let asrChanged = settings.asrModelID != previous.asrModelID
        let cleanupChanged = Self.cleanerID(for: settings) != Self.cleanerID(for: previous)
        let inputChanged = settings.inputDeviceUID != previous.inputDeviceUID
        if asrChanged { transcriber = Self.transcriber(for: settings) }
        if cleanupChanged { cleaner = CleanerCatalog.makeCleaner(id: Self.cleanerID(for: settings)) }
        if inputChanged { recorder = MicrophoneRecorder(deviceUID: settings.inputDeviceUID) }
        configuredSettings = settings
        return (asrChanged || cleanupChanged, inputChanged)
    }
}

actor DemoRecorder: AudioRecorder {
    private var continuation: AsyncStream<AudioEvent>.Continuation?
    private var meter: Task<Void, Never>?

    func start() -> AsyncStream<AudioEvent> {
        let (stream, continuation) = AsyncStream<AudioEvent>.makeStream()
        self.continuation = continuation
        continuation.yield(.chunk(BlurtCore.AudioBuffer(samples: [0])))
        meter = Task {
            while !Task.isCancelled {
                continuation.yield(.level(Float.random(in: 0.15...0.8)))
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
        return stream
    }

    func stop() -> BlurtCore.AudioBuffer {
        cancel()
        return AudioBuffer(samples: Array(repeating: 0, count: 16_000))
    }

    func cancel() {
        continuation?.finish()
        continuation = nil
        meter?.cancel()
        meter = nil
    }

    func prewarm() {}
}

struct DemoContext: ContextProvider {
    func currentContext() async -> DictationContext { .init(appName: "Blurt") }
}

struct DemoInserter: TextInserter {
    func insert(_ text: String) async throws {}
}

final class DemoHotkeys: HotkeyMonitor {
    func start(binding: HotkeyBinding) throws -> AsyncStream<HotkeyEvent> {
        AsyncStream { $0.finish() }
    }
    func stop() {}
}

struct AppPermissions: PermissionChecker {
    func status(_ permission: Permission) -> Bool {
        switch permission {
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .accessibility: AXIsProcessTrusted()
        case .inputMonitoring: CGPreflightListenEventAccess()
        }
    }

    func detailedStatus(_ permission: Permission) -> PermissionStatus {
        SystemPermissionChecker().detailedStatus(permission)
    }

    func request(_ permission: Permission) async {
        switch permission {
        case .microphone:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
            } else { openSystemSettings(for: permission) }
        case .accessibility: openSystemSettings(for: permission)
        case .inputMonitoring:
            if !CGRequestListenEventAccess() { openSystemSettings(for: permission) }
        }
    }

    func openSystemSettings(for permission: Permission) {
        let anchor = switch permission {
        case .microphone: "Privacy_Microphone"
        case .accessibility: "Privacy_Accessibility"
        case .inputMonitoring: "Privacy_ListenEvent"
        }
        Task { @MainActor in
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
                NSWorkspace.shared.open(url)
            }
        }
    }
}
