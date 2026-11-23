import BlurtCore
import Foundation

func coreTests() -> [TestCase] {
    [
        TestCase(name: "core.audioDuration") {
            try expectEqual(AudioBuffer(samples: Array(repeating: 0, count: 16_000)).duration, 1)
        },
        TestCase(name: "core: settings load all legacy shortcut forms") {
            let bindings: [(String, HotkeyBinding)] = [
                (#"{"fn":{}}"#, .fn),
                (#"{"rightOption":{}}"#, .rightOption),
                (#"{"rightCommand":{}}"#, .rightCommand),
                (#"{"custom":{"keyCode":49,"modifiers":524288}}"#, .custom(keyCode: 49, modifiers: 524288)),
            ]
            for (encodedBinding, binding) in bindings {
                let json = """
                {"hotkey":\(encodedBinding),"asrModelID":"speech","cleanupModelID":"cleanup",
                 "cleanupEnabled":false,"styles":["email","casual"],"playSounds":false,
                 "saveHistory":true,"launchAtLogin":false}
                """
                let settings = try JSONDecoder().decode(BlurtSettings.self, from: Data(json.utf8))
                try expectEqual(settings.hotkey, binding)
                try expectEqual(settings.handsFreeHotkey, nil)
                try expectEqual(settings.commandHotkey, nil)
                try expectEqual(settings.styles, [.email: .casual])
                try expectEqual(settings.asrModelID, "speech")
            }
        },
        TestCase(name: "core: settings preserve recorded keys and modifier sides") {
            var settings = BlurtSettings()
            settings.hotkey = .init(keyCode: 2, modifiers: [.leftCommand, .rightShift])
            settings.handsFreeHotkey = .init(keyCode: 96, modifiers: [])
            settings.commandHotkey = .init(keyCode: nil, modifiers: [.leftControl, .rightControl])
            let encoded = try JSONEncoder().encode(settings)
            let decoded = try JSONDecoder().decode(BlurtSettings.self, from: encoded)
            try expectEqual(decoded, settings)
        },
        TestCase(name: "core: shortcuts show their keys and sides") {
            let bindings: [(HotkeyBinding, String)] = [
                (.fn, "fn"),
                (.rightOption, "Right ⌥"),
                (.rightCommand, "Right ⌘"),
                (.init(keyCode: nil, modifiers: [.leftOption]), "Left ⌥"),
                (.init(keyCode: nil, modifiers: [.leftControl, .leftOption]), "⌃ ⌥"),
                (.init(keyCode: nil, modifiers: [.fn, .leftShift]), "fn ⇧"),
                (.init(keyCode: 49, modifiers: [.leftOption]), "⌥ Space"),
                (.init(keyCode: 2, modifiers: [.leftCommand, .rightShift]), "Right ⇧ ⌘ D"),
                (.init(keyCode: 96, modifiers: []), "F5"),
                (.custom(keyCode: 49, modifiers: 524288), "⌥ Space"),
            ]
            for (binding, name) in bindings { try expectEqual(binding.displayName, name) }
        },
        TestCase(name: "core: a lone function key is safe to record") {
            for code: UInt16 in [0, 18, 36, 49, 53] {
                try expect(!HotkeyBinding.canRecord(keyCode: code, modifiers: []))
            }
            try expect(!HotkeyBinding.canRecord(keyCode: 53, modifiers: [.leftOption]))
            try expect(HotkeyBinding.canRecord(keyCode: 96, modifiers: []))
            try expect(HotkeyBinding.canRecord(keyCode: 49, modifiers: [.leftOption]))
        },
    ]
}
