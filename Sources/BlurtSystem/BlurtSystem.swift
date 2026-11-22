import AppKit
import ApplicationServices
import AVFoundation
import BlurtCore

public struct SystemPermissionChecker: PermissionChecker {
    public init() {}

    public func status(_ permission: Permission) -> Bool {
        switch permission {
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .accessibility: AXIsProcessTrusted()
        case .inputMonitoring: CGPreflightListenEventAccess()
        }
    }

    public func detailedStatus(_ permission: Permission) -> PermissionStatus {
        if permission == .microphone, AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            return .notDetermined
        }
        return status(permission) ? .granted : .denied
    }

    public func request(_ permission: Permission) async {
        await MainActor.run {
            switch permission {
            case .microphone: break
            case .accessibility:
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            case .inputMonitoring:
                _ = CGRequestListenEventAccess()
            }
        }
        if permission == .microphone { _ = await AVCaptureDevice.requestAccess(for: .audio) }
    }

    public func openSystemSettings(for permission: Permission) {
        let pane = switch permission {
        case .microphone: "Privacy_Microphone"
        case .accessibility: "Privacy_Accessibility"
        case .inputMonitoring: "Privacy_ListenEvent"
        }
        Task { @MainActor in
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                NSWorkspace.shared.open(url)
            }
        }
    }
}

public enum FnKeySettings {
    public static var isDoNothing: Bool {
        let value = CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, "com.apple.HIToolbox" as CFString)
        return (value as? NSNumber)?.intValue == 0
    }
}
