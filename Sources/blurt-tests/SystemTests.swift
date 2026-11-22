import BlurtCore
import BlurtSystem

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
                try expectEqual(gesture.handle(.controlDown, at: ms(700)), [.pressed, .cancel, .commandPressed])
                try expectEqual(gesture.reset(), [.cancel])
                try expectEqual(gesture.handle(.triggerUp, at: ms(701)), [])
            }
        },
        .init(name: "system: other bindings start immediately and Escape cancels a hold") {
            for binding: HotkeyBinding in [.rightCommand, .rightOption, .custom(keyCode: 0, modifiers: 0)] {
                var gesture = HotkeyGestures(binding: binding)
                try expectEqual(gesture.handle(.triggerDown, at: 0), [.pressed])
                try expectEqual(gesture.handle(.controlDown, at: ms(20)), [])
                try expectEqual(gesture.handle(.triggerUp, at: ms(350)), [.released])
                try expectEqual(gesture.handle(.triggerDown, at: ms(400)), [.pressed])
                try expectEqual(gesture.handle(.escape, at: ms(420)), [.cancel])
                try expectEqual(gesture.handle(.triggerUp, at: ms(430)), [])
            }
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
