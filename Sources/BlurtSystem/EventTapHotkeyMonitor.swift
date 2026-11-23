import ApplicationServices
import BlurtCore
import CoreGraphics
import Foundation
import os

public final class EventTapHotkeyMonitor: HotkeyMonitor {
    private let session = OSAllocatedUnfairLock<TapSession?>(initialState: nil)

    public init() {}
    deinit { stop() }

    public func start(shortcuts: HotkeyShortcuts) throws -> AsyncStream<HotkeyEvent> {
        try session.withLock { current in
            current?.stop()
            current = nil
            guard CGPreflightListenEventAccess() else {
                throw BlurtError.permissionDenied(.inputMonitoring)
            }
            guard AXIsProcessTrusted() else { throw BlurtError.permissionDenied(.accessibility) }
            let (stream, continuation) = AsyncStream.makeStream(of: HotkeyEvent.self)
            let tap = TapSession(shortcuts: shortcuts, continuation: continuation)
            try tap.start()
            current = tap
            continuation.onTermination = { [weak tap] _ in tap?.stop() }
            return stream
        }
    }

    public func stop() {
        session.withLock { current in
            current?.stop()
            current = nil
        }
    }

    public func setHandsFreeLatched(_ latched: Bool) {
        session.withLock { $0?.setHandsFreeLatched(latched) }
    }
}

private final class TapSession: @unchecked Sendable {
    private let lock = NSLock()
    private let continuation: AsyncStream<HotkeyEvent>.Continuation
    private var keyboard: HotkeyKeyboard
    private var port: CFMachPort?
    private var source: CFRunLoopSource?

    init(shortcuts: HotkeyShortcuts, continuation: AsyncStream<HotkeyEvent>.Continuation) {
        self.continuation = continuation
        keyboard = .init(shortcuts: shortcuts, flags: CGEventSource.flagsState(.combinedSessionState))
    }

    func start() throws {
        lock.lock()
        defer { lock.unlock() }
        let mask = [CGEventType.flagsChanged, .keyDown, .keyUp].reduce(CGEventMask(0)) {
            $0 | (1 << $1.rawValue)
        }
        // An active tap lets us drop Escape while a dictation is active.
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask,
                                          callback: tapCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let runLoopSource = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            throw BlurtError.other("Could not start the hotkey event tap.")
        }
        port = tap
        source = runLoopSource
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func stop() {
        lock.lock()
        guard let port else {
            lock.unlock()
            return
        }
        CFMachPortInvalidate(port)
        if let source { CFRunLoopSourceInvalidate(source) }
        self.port = nil
        source = nil
        lock.unlock()
        // Keep the callback context alive until the main run loop leaves any in-flight callback.
        DispatchQueue.main.async { withExtendedLifetime(self) {} }
        continuation.finish()
    }

    func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let port else { return false }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            for output in keyboard.reset(flags: CGEventSource.flagsState(.combinedSessionState)) {
                continuation.yield(output)
            }
            if type == .tapDisabledByTimeout { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        }
        let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let now = DispatchTime.now().uptimeNanoseconds
        let result = keyboard.handle(type, code: code, flags: event.flags,
                                     repeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0, at: now)
        for output in result.events { continuation.yield(output) }
        if result.scheduleTick {
            DispatchQueue.main.asyncAfter(deadline: DispatchTime(uptimeNanoseconds: now + HotkeyGestures.grace)) { [weak self] in
                self?.tick()
            }
        }
        return result.swallow
    }

    func setHandsFreeLatched(_ latched: Bool) {
        lock.lock()
        defer { lock.unlock() }
        keyboard.setHandsFreeLatched(latched)
    }

    private func tick() {
        lock.lock()
        defer { lock.unlock() }
        guard port != nil else { return }
        for output in keyboard.tick(at: DispatchTime.now().uptimeNanoseconds) {
            continuation.yield(output)
        }
    }
}

private func tapCallback(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
                         _ info: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let info else { return Unmanaged.passUnretained(event) }
    let session = Unmanaged<TapSession>.fromOpaque(info).takeUnretainedValue()
    return session.handle(type, event) ? nil : Unmanaged.passUnretained(event)
}
