import BlurtCore

package struct HotkeyGestures {
    package enum Input: Equatable {
        case triggerDown, triggerUp, space, controlDown, controlUp, otherKey, escape, tick
    }

    private enum Hold { case idle, pending, dictation, command, ignored }
    private var hold = Hold.idle
    private var latched = false
    private var lastTap: UInt64?
    private var downAt: UInt64 = 0
    private let fn: Bool
    private let grace: UInt64 = 150_000_000
    private let doubleTap: UInt64 = 300_000_000

    package init(binding: HotkeyBinding) { fn = binding == .fn }

    package mutating func handle(_ input: Input, at time: UInt64) -> [HotkeyEvent] {
        // An input can reach the tap before the main run loop runs the grace timer.
        if hold == .pending, !latched, time >= downAt, time - downAt >= grace {
            hold = .dictation
            return [.pressed] + handle(input, at: time)
        }
        switch input {
        case .triggerDown where hold == .idle:
            if let lastTap, time >= lastTap, time - lastTap <= doubleTap {
                return toggle()
            }
            self.lastTap = nil
            downAt = time
            hold = fn || latched ? .pending : .dictation
            return hold == .dictation ? [.pressed] : []
        case .triggerUp:
            defer { hold = .idle }
            switch hold {
            case .pending: lastTap = time
            case .dictation:
                if time >= downAt, time - downAt < grace { lastTap = time }
                return [.released]
            case .command: return [.commandReleased]
            default: break
            }
        case .space where fn && (hold == .pending || hold == .dictation):
            let cancel: [HotkeyEvent] = hold == .dictation ? [.cancel] : []
            return cancel + toggle()
        case .controlDown where fn && (hold == .pending || hold == .dictation) && !latched:
            let cancel: [HotkeyEvent] = hold == .dictation ? [.cancel] : []
            hold = .command
            return cancel + [.commandPressed]
        case .controlUp where hold == .command:
            hold = .ignored
            return [.commandReleased]
        case .otherKey, .space, .controlDown:
            lastTap = nil
            if hold == .pending && fn { hold = .ignored }
        case .escape where latched || hold == .pending || hold == .dictation || hold == .command:
            latched = false
            if hold != .idle { hold = .ignored }
            lastTap = nil
            return [.cancel]
        default: break
        }
        return []
    }

    package mutating func reset() -> [HotkeyEvent] {
        let active = latched || hold == .dictation || hold == .command
        hold = .idle
        latched = false
        lastTap = nil
        downAt = 0
        return active ? [.cancel] : []
    }

    private mutating func toggle() -> [HotkeyEvent] {
        latched.toggle()
        lastTap = nil
        hold = .ignored
        return [.toggleHandsFree]
    }
}
