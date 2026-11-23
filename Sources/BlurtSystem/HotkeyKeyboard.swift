import BlurtCore
import CoreGraphics
import IOKit.hidsystem

package struct HotkeyModifierState {
    package private(set) var held: Set<HotkeyModifier>

    package init(flags: CGEventFlags = []) {
        held = Set(HotkeyModifier.allCases.filter { modifier in
            flags.contains(modifier.flag) && flags.contains(modifier.sideFlag)
        })
    }

    package mutating func update(_ modifier: HotkeyModifier, flags: CGEventFlags) {
        guard flags.contains(modifier.flag) else {
            held = held.filter { $0.flag != modifier.flag }
            return
        }
        let sides = HotkeyModifier.allCases.reduce(into: CGEventFlags()) {
            if $1.flag == modifier.flag { $0.insert($1.sideFlag) }
        }
        let reported = flags.intersection(sides)
        // Some keyboards report a modifier change without the device-specific bits.
        let down = reported.isEmpty ? !held.contains(modifier) : reported.contains(modifier.sideFlag)
        if down { held.insert(modifier) }
        else { held.remove(modifier) }
    }
}

private extension HotkeyModifier {
    var sideFlag: CGEventFlags {
        let mask = switch self {
        case .fn: NX_SECONDARYFNMASK
        case .leftControl: NX_DEVICELCTLKEYMASK
        case .rightControl: NX_DEVICERCTLKEYMASK
        case .leftOption: NX_DEVICELALTKEYMASK
        case .rightOption: NX_DEVICERALTKEYMASK
        case .leftShift: NX_DEVICELSHIFTKEYMASK
        case .rightShift: NX_DEVICERSHIFTKEYMASK
        case .leftCommand: NX_DEVICELCMDKEYMASK
        case .rightCommand: NX_DEVICERCMDKEYMASK
        }
        return CGEventFlags(rawValue: UInt64(mask))
    }
}

package struct HotkeyKeyboard {
    package struct Result {
        package var events: [HotkeyEvent] = []
        package var swallow = false
        package var scheduleTick = false
    }

    private enum Action: CaseIterable {
        case command, handsFree, dictation

        var down: HotkeyGestures.Input {
            switch self {
            case .dictation: .triggerDown
            case .handsFree: .handsFreeDown
            case .command: .commandDown
            }
        }

        var up: HotkeyGestures.Input? {
            switch self {
            case .dictation: .triggerUp
            case .handsFree: nil
            case .command: .commandUp
            }
        }
    }

    private static let control: Set<HotkeyModifier> = [.leftControl, .rightControl]
    private static let legacyFlags: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl,
                                                    .maskShift, .maskSecondaryFn, .maskAlphaShift, .maskNumericPad]
    private let bindings: [Action: HotkeyBinding]
    private var modifiers: HotkeyModifierState
    private var active: [Action: HotkeyBinding] = [:]
    private var swallowed: Set<UInt16> = []
    private var gestures: HotkeyGestures

    package init(shortcuts: HotkeyShortcuts, flags: CGEventFlags = []) {
        bindings = [.command: shortcuts.command, .handsFree: shortcuts.handsFree,
                    .dictation: shortcuts.dictation].compactMapValues { $0 }
        modifiers = .init(flags: flags)
        gestures = .init(shortcuts: shortcuts)
    }

    package mutating func handle(_ type: CGEventType, code: UInt16, flags: CGEventFlags = [],
                                 repeat isRepeat: Bool = false, at time: UInt64) -> Result {
        if type == .keyUp {
            var result = Result(swallow: swallowed.remove(code) != nil)
            for action in Action.allCases where active[action]?.keyCode == code {
                result.events += release(action, at: time)
            }
            return result
        }
        if type == .keyDown && swallowed.contains(code) { return Result(swallow: true) }

        let modifier = type == .flagsChanged ? HotkeyModifier(rawValue: code) : nil
        let previous = modifiers.held
        if let modifier { modifiers.update(modifier, flags: flags) }
        let held = modifiers.held
        var result = Result()
        if type == .flagsChanged {
            for action in Action.allCases {
                if let binding = active[action], !isHeld(binding, flags: flags) {
                    result.events += release(action, at: time)
                }
            }
        }

        let hadControl = !Self.control.isDisjoint(with: previous)
        let hasControl = !Self.control.isDisjoint(with: held)
        if gestures.controlGesture && hadControl && !hasControl {
            result.events += gestures.handle(.controlUp, at: time)
        }

        let modifierDown = modifier.flatMap { held.contains($0) && !previous.contains($0) ? $0 : nil }
        let keyDown = type == .keyDown && !isRepeat
        if let action = Action.allCases.first(where: { action in
            guard let binding = bindings[action], active[action] == nil, code != 53 else { return false }
            if let keyCode = binding.keyCode {
                guard keyDown && code == keyCode else { return false }
            } else {
                guard let modifierDown, binding.modifiers.contains(modifierDown) else { return false }
            }
            return matches(binding, flags: flags, allowControl: action == .dictation && gestures.controlGesture)
        }), let binding = bindings[action] {
            active[action] = binding
            result.events += gestures.handle(action.down, at: time)
            result.swallow = keyDown
            result.scheduleTick = action == .dictation
            if action == .dictation && gestures.controlGesture && hasControl {
                result.events += gestures.handle(.controlDown, at: time)
            }
        } else if gestures.controlGesture && !hadControl && hasControl {
            result.events += gestures.handle(.controlDown, at: time)
        } else if keyDown && code == 53 {
            let events = gestures.handle(.escape, at: time)
            result.swallow = events.contains(.cancel)
            // The controller can still be processing after the shortcut was released.
            result.events += [.cancel]
        } else if keyDown && code == 49 {
            let events = gestures.handle(.space, at: time)
            result.events += events
            result.swallow = events.contains(.toggleHandsFree)
        } else if keyDown || modifierDown != nil {
            result.events += gestures.handle(.otherKey, at: time)
        }
        if result.swallow { swallowed.insert(code) }
        return result
    }

    package mutating func tick(at time: UInt64) -> [HotkeyEvent] {
        gestures.handle(.tick, at: time)
    }

    package mutating func setHandsFreeLatched(_ latched: Bool) {
        gestures.setHandsFreeLatched(latched)
    }

    package mutating func reset(flags: CGEventFlags) -> [HotkeyEvent] {
        modifiers = .init(flags: flags)
        active.removeAll()
        swallowed.removeAll()
        return gestures.reset()
    }

    private mutating func release(_ action: Action, at time: UInt64) -> [HotkeyEvent] {
        active.removeValue(forKey: action)
        guard let up = action.up else { return [] }
        return gestures.handle(up, at: time)
    }

    private func isHeld(_ binding: HotkeyBinding, flags: CGEventFlags) -> Bool {
        if case .custom = binding {
            // Some flags on legacy key events (e.g. numeric pad) describe the key itself.
            let required = binding.modifierFlags.intersection(Self.legacyFlags)
                .subtracting([.maskNumericPad, .maskSecondaryFn])
            return flags.isSuperset(of: required)
                && (!binding.modifierFlags.contains(.maskSecondaryFn) || modifiers.held.contains(.fn)
                    || flags.contains(.maskSecondaryFn))
        }
        return modifiers.held.isSuperset(of: binding.modifiers)
    }

    private func matches(_ binding: HotkeyBinding, flags: CGEventFlags, allowControl: Bool) -> Bool {
        if case .custom = binding {
            let mask = allowControl ? Self.legacyFlags.subtracting(.maskControl) : Self.legacyFlags
            return flags.intersection(mask) == binding.modifierFlags.intersection(mask)
        }
        let held = allowControl ? modifiers.held.subtracting(Self.control) : modifiers.held
        return held == binding.modifiers
    }
}
