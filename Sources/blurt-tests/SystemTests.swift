import BlurtCore
import BlurtSystem
import CoreGraphics
import IOKit.hidsystem

func systemTests() -> [TestCase] {
    [
        .init(name: "system: Fn hold starts after the grace period") {
            var gesture = HotkeyGestures(binding: .fn)
            try expectEqual(gesture.handle(.triggerDown, at: 0), [])
            try expectEqual(gesture.handle(.tick, at: ms(149)), [])
            try expectEqual(gesture.handle(.tick, at: ms(150)), [.pressed])
            try expectEqual(gesture.handle(.tick, at: ms(160)), [])
            try expectEqual(gesture.handle(.triggerUp, at: ms(500)), [.released])
        },
        .init(name: "system: a late timer preserves the hold and release") {
            var gesture = HotkeyGestures(binding: .fn)
            try expectEqual(gesture.handle(.triggerDown, at: 0), [])
            try expectEqual(gesture.handle(.triggerUp, at: ms(180)), [.pressed, .released])
        },
        .init(name: "system: Fn as a modifier does not start recording or count as a tap") {
            var gesture = HotkeyGestures(binding: .fn)
            try expectEqual(gesture.handle(.triggerDown, at: 0), [])
            try expectEqual(gesture.handle(.otherKey, at: ms(149)), [])
            try expectEqual(gesture.handle(.tick, at: ms(150)), [])
            try expectEqual(gesture.handle(.triggerUp, at: ms(170)), [])
            try expectEqual(gesture.handle(.triggerDown, at: ms(200)), [])
        },
        .init(name: "system: double tap latches and Escape cancels once") {
            var gesture = HotkeyGestures(binding: .fn)
            try expectEqual(gesture.handle(.escape, at: 0), [])
            try expectEqual(gesture.handle(.triggerDown, at: 0), [])
            try expectEqual(gesture.handle(.triggerUp, at: ms(30)), [])
            try expectEqual(gesture.handle(.triggerDown, at: ms(330)), [.toggleHandsFree])
            try expectEqual(gesture.handle(.triggerUp, at: ms(350)), [])
            try expectEqual(gesture.handle(.escape, at: ms(400)), [.cancel])
            try expectEqual(gesture.handle(.escape, at: ms(401)), [])
        },
        .init(name: "system: expired Fn tap and Fn Space toggle") {
            var gesture = HotkeyGestures(binding: .fn)
            _ = gesture.handle(.triggerDown, at: 0)
            _ = gesture.handle(.triggerUp, at: ms(20))
            try expectEqual(gesture.handle(.triggerDown, at: ms(321)), [])
            try expectEqual(gesture.handle(.space, at: ms(330)), [.toggleHandsFree])
            try expectEqual(gesture.handle(.triggerUp, at: ms(350)), [])
            try expectEqual(gesture.handle(.triggerDown, at: ms(500)), [])
            try expectEqual(gesture.handle(.tick, at: ms(660)), [])
            try expectEqual(gesture.handle(.space, at: ms(670)), [.toggleHandsFree])
            try expectEqual(gesture.handle(.triggerUp, at: ms(700)), [])
        },
        .init(name: "system: Fn Control releases on either key and can replace a hold") {
            for release: HotkeyGestures.Input in [.triggerUp, .controlUp] {
                var gesture = HotkeyGestures(binding: .fn)
                _ = gesture.handle(.triggerDown, at: 0)
                try expectEqual(gesture.handle(.controlDown, at: ms(60)), [.commandPressed])
                try expectEqual(gesture.handle(.tick, at: ms(150)), [])
                try expectEqual(gesture.handle(release, at: ms(300)), [.commandReleased])
                try expectEqual(gesture.handle(.triggerUp, at: ms(301)), [])
                try expectEqual(gesture.handle(.triggerDown, at: ms(500)), [])
                try expectEqual(gesture.handle(.controlDown, at: ms(700)), [.pressed, .commandPressed])
                try expectEqual(gesture.reset(), [.cancel])
                try expectEqual(gesture.handle(.triggerUp, at: ms(701)), [])
            }
        },
        .init(name: "system: Control after a tap takes precedence over double tap") {
            var gesture = HotkeyGestures(binding: .fn)
            _ = gesture.handle(.triggerDown, at: 0)
            _ = gesture.handle(.triggerUp, at: ms(20))
            _ = gesture.handle(.controlDown, at: ms(50))
            try expectEqual(gesture.handle(.triggerDown, at: ms(70)), [])
            try expectEqual(gesture.handle(.controlDown, at: ms(70)), [.commandPressed])
            try expectEqual(gesture.handle(.triggerUp, at: ms(330)), [.commandReleased])
        },
        .init(name: "system: recorded bindings support holds, double taps and Escape") {
            let bindings = [
                HotkeyBinding(keyCode: nil, modifiers: [.leftControl, .rightOption]),
                HotkeyBinding(keyCode: 2, modifiers: [.leftCommand, .leftShift]),
                HotkeyBinding(keyCode: nil, modifiers: [.rightShift]),
                HotkeyBinding(keyCode: 96, modifiers: []),
            ]
            for binding in bindings {
                var gesture = HotkeyGestures(binding: binding)
                try expectEqual(gesture.handle(.triggerDown, at: 0), [])
                try expectEqual(gesture.handle(.tick, at: ms(150)), [.pressed])
                try expectEqual(gesture.handle(.triggerUp, at: ms(350)), [.released])
                try expectEqual(gesture.handle(.triggerDown, at: ms(400)), [])
                try expectEqual(gesture.handle(.triggerUp, at: ms(420)), [])
                try expectEqual(gesture.handle(.triggerDown, at: ms(480)), [.toggleHandsFree])
                try expectEqual(gesture.handle(.triggerUp, at: ms(500)), [])
                try expectEqual(gesture.handle(.escape, at: ms(510)), [.cancel])
                try expectEqual(gesture.handle(.triggerDown, at: ms(550)), [])
                try expectEqual(gesture.handle(.tick, at: ms(700)), [.pressed])
                try expectEqual(gesture.handle(.escape, at: ms(710)), [.cancel])
                try expectEqual(gesture.handle(.triggerUp, at: ms(730)), [])
            }
        },
        .init(name: "system: modifier chord matches sides and releases on either side") {
            let binding = HotkeyBinding(keyCode: nil, modifiers: [.leftControl, .rightOption])
            var keyboard = HotkeyKeyboard(shortcuts: .init(dictation: binding))
            let control: CGEventFlags = [.maskControl, deviceFlag(NX_DEVICELCTLKEYMASK)]
            let left: CGEventFlags = [.maskAlternate, deviceFlag(NX_DEVICELALTKEYMASK)]
            let right: CGEventFlags = [.maskAlternate, deviceFlag(NX_DEVICERALTKEYMASK)]
            try expect(!keyboard.handle(.flagsChanged, code: 59, flags: control, at: 0).scheduleTick)
            try expect(!keyboard.handle(.flagsChanged, code: 58, flags: control.union(left), at: ms(10)).scheduleTick)
            _ = keyboard.handle(.flagsChanged, code: 58, flags: control, at: ms(20))
            try expect(keyboard.handle(.flagsChanged, code: 61, flags: control.union(right), at: ms(30)).scheduleTick)
            try expectEqual(keyboard.tick(at: ms(180)), [.pressed])
            try expectEqual(keyboard.handle(.flagsChanged, code: 58, flags: control.union([left, right]),
                                            at: ms(200)).events, [])
            try expectEqual(keyboard.handle(.flagsChanged, code: 61, flags: control.union(left),
                                            at: ms(210)).events, [.released])
            _ = keyboard.handle(.flagsChanged, code: 58, flags: control, at: ms(220))
            try expect(keyboard.handle(.flagsChanged, code: 61, flags: control.union(right), at: ms(240)).scheduleTick)
            try expectEqual(keyboard.tick(at: ms(390)), [.pressed])
            try expectEqual(keyboard.handle(.flagsChanged, code: 59, flags: right, at: ms(400)).events, [.released])
        },
        .init(name: "system: a key chord swallows its key until release even if the modifier comes up first") {
            let binding = HotkeyBinding(keyCode: 49, modifiers: [.leftOption])
            let option: CGEventFlags = [.maskAlternate, deviceFlag(NX_DEVICELALTKEYMASK)]
            var keyboard = HotkeyKeyboard(shortcuts: .init(dictation: binding))
            try expect(!keyboard.handle(.keyDown, code: 49, at: 0).swallow)
            try expect(!keyboard.handle(.keyUp, code: 49, at: ms(10)).swallow)
            _ = keyboard.handle(.flagsChanged, code: 58, flags: option, at: ms(20))
            let down = keyboard.handle(.keyDown, code: 49, flags: option, at: ms(30))
            try expect(down.swallow && down.scheduleTick)
            try expectEqual(keyboard.tick(at: ms(180)), [.pressed])
            try expectEqual(keyboard.handle(.flagsChanged, code: 58, at: ms(200)).events, [.released])
            try expect(keyboard.handle(.keyDown, code: 49, repeat: true, at: ms(210)).swallow)
            let up = keyboard.handle(.keyUp, code: 49, at: ms(220))
            try expect(up.swallow && up.events.isEmpty)
            _ = keyboard.handle(.flagsChanged, code: 58, flags: option, at: ms(250))
            try expect(keyboard.handle(.keyDown, code: 49, flags: option, at: ms(260)).swallow)
            try expectEqual(keyboard.tick(at: ms(410)), [.pressed])
            try expectEqual(keyboard.handle(.keyUp, code: 49, at: ms(420)).events, [.released])
            try expectEqual(keyboard.handle(.flagsChanged, code: 58, at: ms(430)).events, [])
        },
        .init(name: "system: a single right modifier follows its own release when both sides are down") {
            var keyboard = HotkeyKeyboard(shortcuts: .init(dictation: .rightCommand))
            let right: CGEventFlags = [.maskCommand, deviceFlag(NX_DEVICERCMDKEYMASK)]
            let left: CGEventFlags = [.maskCommand, deviceFlag(NX_DEVICELCMDKEYMASK)]
            try expect(!keyboard.handle(.flagsChanged, code: 55, flags: left, at: 0).scheduleTick)
            try expect(!keyboard.handle(.flagsChanged, code: 54, flags: left.union(right), at: ms(10)).scheduleTick)
            _ = keyboard.handle(.flagsChanged, code: 54, flags: left, at: ms(20))
            _ = keyboard.handle(.flagsChanged, code: 55, at: ms(30))
            try expect(keyboard.handle(.flagsChanged, code: 54, flags: right, at: ms(40)).scheduleTick)
            try expectEqual(keyboard.tick(at: ms(190)), [.pressed])
            _ = keyboard.handle(.flagsChanged, code: 55, flags: left.union(right), at: ms(200))
            try expectEqual(keyboard.handle(.flagsChanged, code: 54, flags: left, at: ms(210)).events, [.released])
        },
        .init(name: "system: Space latches modifier shortcuts and Control stays part of a Control chord") {
            let binding = HotkeyBinding(keyCode: nil, modifiers: [.leftControl, .rightOption])
            var keyboard = HotkeyKeyboard(shortcuts: .init(dictation: binding))
            let control: CGEventFlags = [.maskControl, deviceFlag(NX_DEVICELCTLKEYMASK)]
            let option: CGEventFlags = [.maskAlternate, deviceFlag(NX_DEVICERALTKEYMASK)]
            _ = keyboard.handle(.flagsChanged, code: 59, flags: control, at: 0)
            _ = keyboard.handle(.flagsChanged, code: 61, flags: control.union(option), at: ms(5))
            try expectEqual(keyboard.tick(at: ms(155)), [.pressed])
            let space = keyboard.handle(.keyDown, code: 49, flags: control.union(option), at: ms(160))
            try expect(space.swallow)
            try expectEqual(space.events, [.toggleHandsFree])
            try expect(keyboard.handle(.keyUp, code: 49, at: ms(170)).swallow)
            try expectEqual(keyboard.handle(.flagsChanged, code: 61, flags: control, at: ms(180)).events, [])
            let escape = keyboard.handle(.keyDown, code: 53, flags: control, at: ms(190))
            try expect(escape.swallow)
            try expectEqual(escape.events, [.cancel])
            try expect(keyboard.handle(.keyUp, code: 53, at: ms(200)).swallow)
        },
        .init(name: "system: Control can start command mode before or after a recorded key chord") {
            let binding = HotkeyBinding(keyCode: 2, modifiers: [.rightOption])
            let control: CGEventFlags = [.maskControl, deviceFlag(NX_DEVICERCTLKEYMASK)]
            let option: CGEventFlags = [.maskAlternate, deviceFlag(NX_DEVICERALTKEYMASK)]
            var keyboard = HotkeyKeyboard(shortcuts: .init(dictation: binding))
            _ = keyboard.handle(.flagsChanged, code: 62, flags: control, at: 0)
            _ = keyboard.handle(.flagsChanged, code: 61, flags: control.union(option), at: ms(5))
            let down = keyboard.handle(.keyDown, code: 2, flags: control.union(option), at: ms(10))
            try expect(down.swallow)
            try expectEqual(down.events, [.commandPressed])
            try expectEqual(keyboard.handle(.flagsChanged, code: 62, flags: option, at: ms(200)).events,
                            [.commandReleased])
            try expect(keyboard.handle(.keyUp, code: 2, at: ms(210)).swallow)
            _ = keyboard.handle(.keyDown, code: 2, flags: option, at: ms(220))
            try expectEqual(keyboard.tick(at: ms(370)), [.pressed])
            try expectEqual(keyboard.handle(.flagsChanged, code: 62, flags: control.union(option),
                                            at: ms(380)).events, [.commandPressed])
            try expectEqual(keyboard.handle(.keyUp, code: 2, at: ms(390)).events, [.commandReleased])
        },
        .init(name: "system: dedicated shortcuts replace Space and Control gestures") {
            let command = HotkeyBinding(keyCode: nil, modifiers: [.leftControl, .rightOption])
            let handsFree = HotkeyBinding(keyCode: 96, modifiers: [])
            var keyboard = HotkeyKeyboard(shortcuts: .init(dictation: .fn, handsFree: handsFree, command: command))
            let control: CGEventFlags = [.maskControl, deviceFlag(NX_DEVICELCTLKEYMASK)]
            let option: CGEventFlags = [.maskAlternate, deviceFlag(NX_DEVICERALTKEYMASK)]
            _ = keyboard.handle(.flagsChanged, code: 63, flags: .maskSecondaryFn, at: 0)
            let space = keyboard.handle(.keyDown, code: 49, flags: .maskSecondaryFn, at: ms(5))
            try expect(!space.swallow && space.events.isEmpty)
            try expectEqual(keyboard.handle(.flagsChanged, code: 59, flags: control.union(.maskSecondaryFn),
                                            at: ms(10)).events, [])
            _ = keyboard.handle(.flagsChanged, code: 63, flags: control, at: ms(15))
            try expectEqual(keyboard.handle(.flagsChanged, code: 61, flags: control.union(option),
                                            at: ms(20)).events, [.commandPressed])
            try expectEqual(keyboard.handle(.flagsChanged, code: 61, flags: control, at: ms(30)).events,
                            [.commandReleased])
            _ = keyboard.handle(.flagsChanged, code: 59, at: ms(40))
            let toggle = keyboard.handle(.keyDown, code: 96, flags: .maskSecondaryFn, at: ms(50))
            try expect(toggle.swallow)
            try expectEqual(toggle.events, [.toggleHandsFree])
            try expect(keyboard.handle(.keyUp, code: 96, at: ms(60)).swallow)
            try expectEqual(keyboard.handle(.keyDown, code: 96, at: ms(70)).events, [.toggleHandsFree])
        },
        .init(name: "system: Fn chords follow physical Fn and accept aggregate modifier flags") {
            let binding = HotkeyBinding(keyCode: nil, modifiers: [.fn, .leftShift])
            var keyboard = HotkeyKeyboard(shortcuts: .init(dictation: binding))
            let flags: CGEventFlags = [.maskSecondaryFn, .maskShift]
            try expect(!keyboard.handle(.flagsChanged, code: 56, flags: flags, at: 0).scheduleTick)
            try expect(keyboard.handle(.flagsChanged, code: 63, flags: flags, at: ms(10)).scheduleTick)
            try expectEqual(keyboard.tick(at: ms(160)), [.pressed])
            try expectEqual(keyboard.handle(.flagsChanged, code: 63, flags: .maskShift, at: ms(170)).events, [.released])
        },
        .init(name: "system: categories use app IDs and complete host labels") {
            let apps: [(String, AppCategory)] = [
                ("com.tinyspeck.slackmacgap", .workMessage), ("com.hnc.Discord", .personalMessage),
                ("com.apple.iChat", .personalMessage), ("net.whatsapp.WhatsApp", .personalMessage),
                ("ru.keepcoder.Telegram", .personalMessage), ("com.superhuman.electron", .email),
                ("com.microsoft.Outlook", .email), ("com.apple.mail", .email),
                ("com.microsoft.VSCode", .code), ("com.todesktop.230313mzl4w4u92", .code),
                ("com.apple.dt.Xcode", .code), ("com.apple.Terminal", .code),
                ("com.googlecode.iterm2", .code), ("com.mitchellh.ghostty", .code),
                ("dev.warp.Warp-Stable", .code), ("com.jetbrains.intellij", .code),
                ("notion.id", .document), ("com.apple.iWork.Pages", .document),
                ("com.microsoft.Word", .document), ("md.obsidian", .document),
            ]
            for (id, category) in apps {
                try expectEqual(AppCategorizer.category(bundleID: id), category)
            }
            let hosts: [(String, AppCategory)] = [
                ("MAIL.GOOGLE.COM.", .email), ("docs.google.com", .document),
                ("team.slack.com", .workMessage), ("discord.com", .personalMessage),
                ("fakeslack.com", .other), ("mail.google.com.example.org", .other),
            ]
            for (host, category) in hosts {
                try expectEqual(AppCategorizer.category(bundleID: "com.apple.Safari", urlHost: host), category)
            }
            try expectEqual(AppCategorizer.category(bundleID: nil), .other)
        },
        .init(name: "system: cursor offsets use UTF-16 and context uses at most 500 characters") {
            let prefix = "a🙂e\u{301}"
            try expectEqual(AXContextProvider.textBeforeCursor(prefix + "suffix", utf16Offset: 5), prefix)
            try expectEqual(AXContextProvider.textBeforeCursor(prefix, utf16Offset: 2), nil)
            try expectEqual(AXContextProvider.textBeforeCursor(prefix, utf16Offset: -1), nil)
            try expectEqual(AXContextProvider.textBeforeCursor(prefix, utf16Offset: 6), nil)
            try expectEqual(AXContextProvider.textBeforeCursor(prefix, utf16Offset: 0), "")
            let long = "start" + String(repeating: "🙂", count: 500)
            try expectEqual(AXContextProvider.textBeforeCursor(long, utf16Offset: 1005),
                            String(repeating: "🙂", count: 500))
        },
    ]
}

private func ms(_ milliseconds: UInt64) -> UInt64 { milliseconds * 1_000_000 }

private func deviceFlag(_ mask: Int32) -> CGEventFlags { CGEventFlags(rawValue: UInt64(mask)) }
