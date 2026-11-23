import Foundation

public enum HotkeyEvent: Sendable, Equatable {
    /// Push-to-talk key went down.
    case pressed
    /// Push-to-talk key released.
    case released
    /// Hands-free toggle (e.g. Fn+Space, or double-tap Fn): start/stop latch.
    case toggleHandsFree
    /// Command-mode chord pressed / released (e.g. Fn+Ctrl).
    case commandPressed
    case commandReleased
    /// Escape while recording.
    case cancel
}

public protocol HotkeyMonitor: AnyObject, Sendable {
    /// Starts a CGEventTap. Throws `BlurtError.permissionDenied(.inputMonitoring/.accessibility)` if not trusted.
    func start(shortcuts: HotkeyShortcuts) throws -> AsyncStream<HotkeyEvent>
    func setHandsFreeLatched(_ latched: Bool)
    func stop()
}

public extension HotkeyMonitor {
    func start(binding: HotkeyBinding) throws -> AsyncStream<HotkeyEvent> {
        try start(shortcuts: .init(dictation: binding))
    }

    func setHandsFreeLatched(_ latched: Bool) {}
}

public protocol ContextProvider: Sendable {
    /// Snapshot of the frontmost app and focused text field. Must return in < 30 ms; fields are best-effort.
    func currentContext() async -> DictationContext
}

public protocol TextInserter: Sendable {
    /// Inserts text at the cursor of the frontmost app (replacing the selection if any).
    /// Strategy: AX `kAXSelectedTextAttribute` set where reliable, else pasteboard + synthetic Cmd-V
    /// with the previous clipboard restored afterwards.
    func insert(_ text: String) async throws
}

public enum Permission: String, Sendable, CaseIterable {
    case microphone, accessibility, inputMonitoring
}

public enum PermissionStatus: Sendable, Equatable {
    case notDetermined, denied, granted
}

public protocol PermissionChecker: Sendable {
    func detailedStatus(_ permission: Permission) -> PermissionStatus
    func status(_ permission: Permission) -> Bool
    func request(_ permission: Permission) async
    func openSystemSettings(for permission: Permission)
}

public extension PermissionChecker {
    func detailedStatus(_ permission: Permission) -> PermissionStatus {
        status(permission) ? .granted : .denied
    }
}
