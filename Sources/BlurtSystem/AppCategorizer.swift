import BlurtCore

public enum AppCategorizer {
    private static let bundles: [AppCategory: Set<String>] = [
        .workMessage: ["com.tinyspeck.slackmacgap", "com.microsoft.teams", "com.microsoft.teams2"],
        .personalMessage: ["com.hnc.discord", "com.apple.ichat", "com.apple.mobilesms", "net.whatsapp.whatsapp",
                           "ru.keepcoder.telegram", "org.telegram.desktop", "org.whispersystems.signal-desktop"],
        .email: ["com.apple.mail", "com.microsoft.outlook", "com.superhuman.electron"],
        .code: ["com.microsoft.vscode", "com.microsoft.vscodeinsiders", "com.todesktop.230313mzl4w4u92",
                "com.apple.dt.xcode", "com.apple.terminal", "com.googlecode.iterm2",
                "com.mitchellh.ghostty", "dev.warp.warp-stable", "dev.zed.zed"],
        .document: ["notion.id", "com.apple.iwork.pages", "com.microsoft.word", "md.obsidian"],
    ]
    private static let hosts: [AppCategory: Set<String>] = [
        .workMessage: ["slack.com", "teams.microsoft.com", "teams.cloud.microsoft"],
        .personalMessage: ["discord.com", "web.whatsapp.com", "web.telegram.org", "messages.google.com"],
        .email: ["mail.google.com", "outlook.com", "outlook.office.com", "outlook.office365.com", "mail.superhuman.com"],
        .code: ["vscode.dev", "github.dev"],
        .document: ["docs.google.com", "notion.so", "notion.site", "word.cloud.microsoft"],
    ]
    static let browsers: Set<String> = [
        "com.apple.safari", "com.google.chrome", "company.thebrowser.browser",
        "com.brave.browser", "com.microsoft.edgemac",
    ]

    public static func category(bundleID: String?, urlHost: String? = nil) -> AppCategory {
        if let host = urlHost?.lowercased().trimmingSuffixDot {
            for (category, domains) in hosts where domains.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
                return category
            }
        }
        if let id = bundleID?.lowercased() {
            if id.hasPrefix("com.jetbrains.") { return .code }
            for (category, ids) in bundles where ids.contains(id) { return category }
        }
        return .other
    }
}

private extension String {
    var trimmingSuffixDot: String { hasSuffix(".") ? String(dropLast()) : self }
}
