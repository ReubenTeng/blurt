import ApplicationServices
import BlurtCore
import CoreGraphics
import Foundation
import os

public final class EventTapHotkeyMonitor: HotkeyMonitor {
    private let session = OSAllocatedUnfairLock<TapSession?>(initialState: nil)

    public init() {}
    deinit { stop() }

    public func start(binding: HotkeyBinding) throws -> AsyncStream<HotkeyEvent> {
        try session.withLock { current in
            current?.stop()
            current = nil
            guard CGPreflightListenEventAccess() else {
                throw BlurtError.permissionDenied(.inputMonitoring)
            }
            guard AXIsProcessTrusted() else { throw BlurtError.permissionDenied(.accessibility) }
            let (stream, continuation) = AsyncStream.makeStream(of: HotkeyEvent.self)
            let tap = TapSession(binding: binding, continuation: continuation)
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
}

private final class TapSession: @unchecked Sendable {
    private let lock = NSLock()
    private let binding: HotkeyBinding
    private let continuation: AsyncStream<HotkeyEvent>.Continuation
    private var gestures: HotkeyGestures
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var triggerHeld = false
    private var escapeSuppressed = false
    private var generation = 0

    init(binding: HotkeyBinding, continuation: AsyncStream<HotkeyEvent>.Continuation) {
        self.binding = binding
        self.continuation = continuation
        gestures = .init(binding: binding)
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
            for output in gestures.reset() { continuation.yield(output) }
            triggerHeld = false
            escapeSuppressed = false
            generation += 1
            if type == .tapDisabledByTimeout { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        }
        let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        if code == 53 {
            if type == .keyUp, escapeSuppressed {
                escapeSuppressed = false
                return true
            }
            if type == .keyDown, escapeSuppressed { return true }
        }
        guard let input = input(type, code, flags, event) else { return false }
        let now = DispatchTime.now().uptimeNanoseconds
        let outputs = gestures.handle(input, at: now)
        for output in outputs { continuation.yield(output) }
        if input == .triggerDown, binding == .fn {
            generation += 1
            let ticket = generation
            DispatchQueue.main.asyncAfter(deadline: DispatchTime(uptimeNanoseconds: now + 150_000_000)) { [weak self] in
                self?.tick(ticket)
            }
            if flags.contains(.maskControl) {
                for output in gestures.handle(.controlDown, at: now) { continuation.yield(output) }
            }
        }
        if input == .escape {
            if outputs.contains(.cancel) {
                escapeSuppressed = true
                return true
            }
            // The controller can still be transcribing or cleaning after key-up.
            continuation.yield(.cancel)
        }
        return false
    }

    private func tick(_ ticket: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard port != nil, generation == ticket else { return }
        for output in gestures.handle(.tick, at: DispatchTime.now().uptimeNanoseconds) {
            continuation.yield(output)
        }
    }

    private func input(_ type: CGEventType, _ code: UInt16, _ flags: CGEventFlags,
                       _ event: CGEvent) -> HotkeyGestures.Input? {
        switch binding {
        case .fn where type == .flagsChanged && code == 63:
            return trigger(flags.contains(.maskSecondaryFn))
        case .rightOption where type == .flagsChanged && code == 61:
            return trigger(flags.rawValue & 0x40 != 0)
        case .rightCommand where type == .flagsChanged && code == 54:
            return trigger(flags.rawValue & 0x10 != 0)
        case let .custom(keyCode, modifiers) where code == keyCode:
            let relevant: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl,
                                          .maskShift, .maskSecondaryFn, .maskAlphaShift, .maskNumericPad]
            if type == .keyUp { return trigger(false) }
            if type == .keyDown, flags.intersection(relevant) == CGEventFlags(rawValue: modifiers).intersection(relevant) {
                return trigger(true)
            }
        default: break
        }
        if type == .flagsChanged, code == 59 || code == 62 {
            return flags.contains(.maskControl) ? .controlDown : .controlUp
        }
        guard type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return nil }
        if code == 53 { return .escape }
        if code == 49 { return .space }
        return .otherKey
    }

    private func trigger(_ down: Bool) -> HotkeyGestures.Input? {
        guard down != triggerHeld else { return nil }
        triggerHeld = down
        return down ? .triggerDown : .triggerUp
    }
}

private func tapCallback(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
                         _ info: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let info else { return Unmanaged.passUnretained(event) }
    let session = Unmanaged<TapSession>.fromOpaque(info).takeUnretainedValue()
    return session.handle(type, event) ? nil : Unmanaged.passUnretained(event)
}
