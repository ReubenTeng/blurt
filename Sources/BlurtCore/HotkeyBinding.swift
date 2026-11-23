import CoreGraphics

public enum HotkeyModifier: UInt16, Sendable, Codable, Hashable, CaseIterable {
    case fn = 63
    case leftControl = 59, rightControl = 62
    case leftOption = 58, rightOption = 61
    case leftShift = 56, rightShift = 60
    case leftCommand = 55, rightCommand = 54

    package var flag: CGEventFlags {
        switch self {
        case .fn: .maskSecondaryFn
        case .leftControl, .rightControl: .maskControl
        case .leftOption, .rightOption: .maskAlternate
        case .leftShift, .rightShift: .maskShift
        case .leftCommand, .rightCommand: .maskCommand
        }
    }

    private var symbol: String {
        switch self {
        case .fn: "fn"
        case .leftControl, .rightControl: "⌃"
        case .leftOption, .rightOption: "⌥"
        case .leftShift, .rightShift: "⇧"
        case .leftCommand, .rightCommand: "⌘"
        }
    }

    fileprivate func displayName(single: Bool) -> String {
        switch self {
        case .fn: symbol
        case .rightControl, .rightOption, .rightShift, .rightCommand: "Right \(symbol)"
        default: single ? "Left \(symbol)" : symbol
        }
    }
}

public enum HotkeyBinding: Sendable, Codable, Hashable {
    case fn
    case rightOption
    case rightCommand
    // Saved shortcuts from before left and right modifiers were recorded separately.
    case custom(keyCode: UInt16, modifiers: UInt64)
    case chord(keyCode: UInt16?, modifiers: Set<HotkeyModifier>)

    public init(keyCode: UInt16?, modifiers: Set<HotkeyModifier>) {
        switch (keyCode, modifiers) {
        case (nil, [.fn]): self = .fn
        case (nil, [.rightOption]): self = .rightOption
        case (nil, [.rightCommand]): self = .rightCommand
        default: self = .chord(keyCode: keyCode, modifiers: modifiers)
        }
    }

    package var keyCode: UInt16? {
        switch self {
        case let .custom(keyCode, _): keyCode
        case let .chord(keyCode, _): keyCode
        default: nil
        }
    }

    package var modifiers: Set<HotkeyModifier> {
        switch self {
        case .fn: [.fn]
        case .rightOption: [.rightOption]
        case .rightCommand: [.rightCommand]
        case .custom: []
        case let .chord(_, modifiers): modifiers
        }
    }

    package var modifierFlags: CGEventFlags {
        if case let .custom(_, flags) = self { return CGEventFlags(rawValue: flags) }
        return modifiers.reduce(into: CGEventFlags()) { $0.insert($1.flag) }
    }

    public var displayName: String {
        var parts: [String]
        if case .custom = self {
            let symbols: [(CGEventFlags, String)] = [
                (.maskSecondaryFn, "fn"), (.maskControl, "⌃"), (.maskAlternate, "⌥"),
                (.maskShift, "⇧"), (.maskCommand, "⌘"), (.maskAlphaShift, "Caps Lock"),
            ]
            parts = symbols.compactMap { modifierFlags.contains($0.0) ? $0.1 : nil }
        } else {
            parts = HotkeyModifier.allCases.filter { modifiers.contains($0) }.map {
                $0.displayName(single: keyCode == nil && modifiers.count == 1)
            }
        }
        if let keyCode { parts.append(Self.keyName(keyCode)) }
        return parts.joined(separator: " ")
    }

    package static func canRecord(keyCode: UInt16, modifiers: Set<HotkeyModifier>) -> Bool {
        keyCode != 53 && (!modifiers.isEmpty || functionKeys[keyCode] != nil)
    }

    private static func keyName(_ code: UInt16) -> String {
        if let number = functionKeys[code] { return "F\(number)" }
        return keyNames[code] ?? "Key \(code)"
    }

    private static let functionKeys: [UInt16: Int] = [
        122: 1, 120: 2, 99: 3, 118: 4, 96: 5, 97: 6, 98: 7, 100: 8, 101: 9, 109: 10,
        103: 11, 111: 12, 105: 13, 107: 14, 113: 15, 106: 16, 64: 17, 79: 18, 80: 19, 90: 20,
    ]

    private static let keyNames: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
        10: "§", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2",
        20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "−", 28: "8",
        29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "Return",
        37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M",
        47: ".", 48: "Tab", 49: "Space", 50: "`", 51: "Delete", 53: "Esc",
        65: "Keypad .", 67: "Keypad *", 69: "Keypad +", 71: "Clear", 75: "Keypad /", 76: "Enter",
        78: "Keypad −", 81: "Keypad =", 82: "Keypad 0", 83: "Keypad 1", 84: "Keypad 2",
        85: "Keypad 3", 86: "Keypad 4", 87: "Keypad 5", 88: "Keypad 6", 89: "Keypad 7",
        91: "Keypad 8", 92: "Keypad 9", 114: "Help", 115: "Home", 116: "Page Up",
        117: "Forward Delete", 119: "End", 121: "Page Down", 123: "←", 124: "→", 125: "↓", 126: "↑",
    ]
}

public struct HotkeyShortcuts: Sendable, Equatable {
    public let dictation: HotkeyBinding
    public let handsFree: HotkeyBinding?
    public let command: HotkeyBinding?

    public init(dictation: HotkeyBinding, handsFree: HotkeyBinding? = nil, command: HotkeyBinding? = nil) {
        self.dictation = dictation
        self.handsFree = handsFree
        self.command = command
    }
}
