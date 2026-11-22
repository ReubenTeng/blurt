import AppKit
import ApplicationServices
import Carbon
import BlurtCore

private func checkSecureInput() throws {
    guard !IsSecureEventInputEnabled() else {
        throw BlurtError.insertionFailed("Secure keyboard input is active.")
    }
}

public struct AXTextInserter: TextInserter {
    public init() {}

    @MainActor
    public func insert(_ text: String) async throws {
        try checkSecureInput()
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              try insertIfSupported(text, pid: pid) else {
            throw BlurtError.insertionFailed("The focused field does not support Accessibility insertion.")
        }
    }

    @MainActor
    fileprivate func insertIfSupported(_ text: String, pid: pid_t) throws -> Bool {
        let reader = AXReader(deadline: .now + .milliseconds(30))
        let app = AXUIElementCreateApplication(pid)
        guard let field = reader.element(app, kAXFocusedUIElementAttribute) else { return false }
        if reader.read(field, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole {
            throw BlurtError.insertionFailed("The focused field is secure.")
        }
        guard let role = reader.read(field, kAXRoleAttribute) as? String,
              role == kAXTextAreaRole || role == kAXTextFieldRole,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        try checkSecureInput()
        var settable = DarwinBoolean(false)
        let attribute = kAXSelectedTextAttribute as CFString
        guard AXUIElementIsAttributeSettable(field, attribute, &settable) == .success,
              settable.boolValue else { return false }
        let result = AXUIElementSetAttributeValue(field, attribute, text as CFString)
        switch result {
        case .success: return true
        case .attributeUnsupported, .notImplemented: return false
        default:
            throw BlurtError.insertionFailed("Accessibility insertion failed (\(result.rawValue)).")
        }
    }
}

public struct PasteboardTextInserter: TextInserter {
    public init() {}

    @MainActor
    public func insert(_ text: String) async throws {
        try checkSecureInput()
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            throw BlurtError.insertionFailed("No frontmost app.")
        }
        try await ClipboardInsertion.shared.insert(text, pid: pid)
    }
}

public struct SmartTextInserter: TextInserter {
    private static let nativeApps: Set<String> = ["com.apple.textedit", "com.apple.notes", "com.apple.mail"]
    public init() {}

    @MainActor
    public func insert(_ text: String) async throws {
        guard let target = NSWorkspace.shared.frontmostApplication else {
            throw BlurtError.insertionFailed("No frontmost app.")
        }
        try await insert(text, pid: target.processIdentifier, bundleID: target.bundleIdentifier)
    }

    @MainActor
    @discardableResult
    public func insert(_ text: String, pid: pid_t, bundleID: String?) async throws -> ContinuousClock.Instant {
        try checkSecureInput()
        guard let target = NSWorkspace.shared.frontmostApplication,
              target.processIdentifier == pid, target.bundleIdentifier == bundleID else {
            throw BlurtError.insertionFailed("The frontmost app changed before insertion.")
        }
        if let id = target.bundleIdentifier?.lowercased(), Self.nativeApps.contains(id),
           try AXTextInserter().insertIfSupported(text, pid: pid) { return .now }
        return try await ClipboardInsertion.shared.insert(text, pid: pid)
    }
}

@MainActor
private final class ClipboardInsertion {
    static let shared = ClipboardInsertion()
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    @discardableResult
    func insert(_ text: String, pid: pid_t) async throws -> ContinuousClock.Instant {
        if busy {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            busy = true
        }
        defer {
            if waiters.isEmpty { busy = false }
            else { waiters.removeFirst().resume() }
        }

        try Task.checkCancellation()
        try checkSecureInput()
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            throw BlurtError.insertionFailed("The frontmost app changed before insertion.")
        }
        let reader = AXReader(deadline: .now + .milliseconds(20))
        if let field = reader.element(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute),
           reader.read(field, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole {
            throw BlurtError.insertionFailed("The focused field is secure.")
        }
        guard CGPreflightPostEventAccess(),
              let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false) else {
            throw BlurtError.insertionFailed("Could not create the paste shortcut. Check Accessibility access.")
        }
        down.flags = .maskCommand
        up.flags = .maskCommand

        let board = NSPasteboard.general
        let originalChange = board.changeCount
        let original = try (board.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                guard let data = item.data(forType: type), copy.setData(data, forType: type) else {
                    throw BlurtError.insertionFailed("Could not save all clipboard data.")
                }
            }
            return copy
        }
        let replacement = NSPasteboardItem()
        guard replacement.setString(text, forType: .string),
              replacement.setData(Data(), forType: .init("org.nspasteboard.TransientType")),
              replacement.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")),
              board.changeCount == originalChange,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            throw BlurtError.insertionFailed("The clipboard or frontmost app changed before insertion.")
        }
        try checkSecureInput()
        board.clearContents()
        if !board.writeObjects([replacement]) {
            try restore(original, to: board)
            throw BlurtError.insertionFailed("Could not write the temporary clipboard item.")
        }
        let temporaryChange = board.changeCount
        down.postToPid(pid)
        up.postToPid(pid)
        let posted = ContinuousClock.now

        let delay = text.utf8.count > 4096 ? 250 : 150
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay)) { continuation.resume() }
        }
        if board.changeCount == temporaryChange { try restore(original, to: board) }
        return posted
    }

    private func restore(_ items: [NSPasteboardItem], to board: NSPasteboard) throws {
        board.clearContents()
        guard items.isEmpty || board.writeObjects(items) else {
            throw BlurtError.insertionFailed("Could not restore the clipboard.")
        }
    }
}
