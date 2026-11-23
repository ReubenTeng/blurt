import BlurtCore

package struct HotkeyGestures {
    package enum Input: Equatable {
        case triggerDown, triggerUp, space, controlDown, controlUp
        case handsFreeDown, commandDown, commandUp, otherKey, escape, tick
    }

    private enum Hold { case idle, pending, dictation, command, ignored }
    private var hold = Hold.idle
    private var latched = false
    private var commandHeld = false
    private var lastTap: UInt64?
    private var downAt: UInt64 = 0
    private let modifierOnly: Bool
    private let spaceGesture: Bool
    package let controlGesture: Bool
    package static let grace: UInt64 = 150_000_000
    private let doubleTap: UInt64 = 300_000_000

    package init(binding: HotkeyBinding) { self.init(shortcuts: .init(dictation: binding)) }

    package init(shortcuts: HotkeyShortcuts) {
        modifierOnly = shortcuts.dictation.keyCode == nil
        spaceGesture = shortcuts.handsFree == nil && modifierOnly
        controlGesture = shortcuts.command == nil && !shortcuts.dictation.modifierFlags.contains(.maskControl)
    }

    package mutating func handle(_ input: Input, at time: UInt64) -> [HotkeyEvent] {
        // An input can reach the tap before the main run loop runs the grace timer.
        if hold == .pending, !latched, time >= downAt, time - downAt >= Self.grace {
            hold = .dictation
            return [.pressed] + handle(input, at: time)
        }
        switch input {
        case .triggerDown where hold == .idle && !commandHeld:
            if let lastTap, time >= lastTap, time - lastTap <= doubleTap {
                return toggle()
            }
            self.lastTap = nil
            downAt = time
            hold = .pending
        case .triggerUp:
            defer { hold = .idle }
            switch hold {
            case .pending:
                if time >= downAt, time - downAt < Self.grace { lastTap = time }
            case .dictation: return [.released]
            case .command: return [.commandReleased]
            default: break
            }
        case .space where spaceGesture && (hold == .pending || hold == .dictation):
            return toggle()
        case .handsFreeDown where !commandHeld && hold != .command:
            return toggle()
        case .controlDown where controlGesture && (hold == .pending || hold == .dictation) && !latched:
            hold = .command
            return [.commandPressed]
        case .controlUp where hold == .command:
            hold = .ignored
            return [.commandReleased]
        case .commandDown where !latched:
            lastTap = nil
            commandHeld = true
            if hold != .idle { hold = .ignored }
            return [.commandPressed]
        case .commandUp where commandHeld:
            commandHeld = false
            return [.commandReleased]
        case .otherKey, .space, .controlDown:
            lastTap = nil
            if hold == .pending && modifierOnly { hold = .ignored }
        case .escape:
            let active = latched || commandHeld || hold == .pending || hold == .dictation || hold == .command
            latched = false
            commandHeld = false
            if hold != .idle { hold = .ignored }
            lastTap = nil
            if active { return [.cancel] }
        default: break
        }
        return []
    }

    package mutating func reset() -> [HotkeyEvent] {
        let active = latched || commandHeld || hold == .dictation || hold == .command
        hold = .idle
        latched = false
        commandHeld = false
        lastTap = nil
        downAt = 0
        return active ? [.cancel] : []
    }

    package mutating func setHandsFreeLatched(_ latched: Bool) {
        self.latched = latched
    }

    private mutating func toggle() -> [HotkeyEvent] {
        latched.toggle()
        lastTap = nil
        if hold != .idle { hold = .ignored }
        return [.toggleHandsFree]
    }
}
