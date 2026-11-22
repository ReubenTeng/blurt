import AppKit
import ApplicationServices
import Carbon
import BlurtCore

public struct AXContextProvider: ContextProvider {
    public init() {}

    public func currentContext() async -> DictationContext {
        let deadline = ContinuousClock.now + .milliseconds(30)
        let app = await MainActor.run {
            let front = NSWorkspace.shared.frontmostApplication
            return (front?.processIdentifier, front?.bundleIdentifier, front?.localizedName)
        }
        var context = DictationContext(appBundleID: app.1, appName: app.2,
                                       category: AppCategorizer.category(bundleID: app.1))
        guard let pid = app.0, ContinuousClock.now < deadline, !IsSecureEventInputEnabled() else { return context }
        let reader = AXReader(deadline: deadline)
        let application = AXUIElementCreateApplication(pid)
        let focused = reader.element(application, kAXFocusedUIElementAttribute)
        let window = reader.element(application, kAXFocusedWindowAttribute)
        if let window { context.windowTitle = reader.read(window, kAXTitleAttribute) as? String }
        if let focused, reader.read(focused, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole {
            context.selectedText = reader.read(focused, kAXSelectedTextAttribute) as? String
            if let range = reader.read(focused, kAXSelectedTextRangeAttribute),
               CFGetTypeID(range) == AXValueGetTypeID(),
               let value = reader.read(focused, kAXValueAttribute) as? String {
                var selection = CFRange()
                if AXValueGetValue(range as! AXValue, .cfRange, &selection) {
                    context.textBeforeCursor = Self.textBeforeCursor(value, utf16Offset: selection.location)
                }
            }
        }
        if let id = app.1?.lowercased(), AppCategorizer.browsers.contains(id), let window {
            context.urlHost = reader.browserHost(window: window, focused: focused)
            context.category = AppCategorizer.category(bundleID: app.1, urlHost: context.urlHost)
        }
        return context
    }

    package static func textBeforeCursor(_ text: String, utf16Offset: Int) -> String? {
        let utf16 = text.utf16
        guard utf16Offset >= 0,
              let offset = utf16.index(utf16.startIndex, offsetBy: utf16Offset, limitedBy: utf16.endIndex),
              let scalarIndex = offset.samePosition(in: text.unicodeScalars) else { return nil }
        return String(text[..<scalarIndex].suffix(500))
    }
}

struct AXReader {
    let deadline: ContinuousClock.Instant

    func read(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { return nil }
        let timeout = Float(Double(remaining.components.seconds) + Double(remaining.components.attoseconds) / 1e18)
        guard AXUIElementSetMessagingTimeout(element, timeout) == .success else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    func element(_ source: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = read(source, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    func browserHost(window: AXUIElement, focused: AXUIElement?) -> String? {
        if let host = host(read(window, kAXDocumentAttribute)) ?? host(read(window, kAXURLAttribute)) {
            return host
        }
        var ancestor = focused
        for _ in 0..<10 {
            guard let element = ancestor, ContinuousClock.now < deadline else { break }
            if read(element, kAXRoleAttribute) as? String == "AXWebArea",
               let host = host(read(element, kAXURLAttribute)) { return host }
            if CFEqual(element, window) { break }
            ancestor = self.element(element, kAXParentAttribute)
        }
        // When the browser chrome has focus, look for the active tab's web area.
        var queue = [window]
        var index = 0
        while index < queue.count, index < 24, ContinuousClock.now < deadline {
            let element = queue[index]
            index += 1
            if read(element, kAXRoleAttribute) as? String == "AXWebArea" {
                if let host = host(read(element, kAXURLAttribute)) { return host }
                continue
            }
            if queue.count < 24, let children = read(element, kAXChildrenAttribute) as? [AXUIElement] {
                queue.append(contentsOf: children.prefix(24 - queue.count))
            }
        }
        return nil
    }

    private func host(_ value: CFTypeRef?) -> String? {
        let url = (value as? URL) ?? (value as? String).flatMap { URL(string: $0) }
        guard let url, url.scheme == "https" || url.scheme == "http" else { return nil }
        return url.host
    }
}
