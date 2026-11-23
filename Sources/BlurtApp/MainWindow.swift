import AppKit
import BlurtCore
import SwiftUI

enum MainWindowPage: String, CaseIterable, Identifiable {
    case home, history, dictionary, snippets, style, meetings

    var id: Self { self }
    var label: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .home: "house"
        case .history: "clock"
        case .dictionary: "book"
        case .snippets: "text.badge.plus"
        case .style: "textformat"
        case .meetings: "text.bubble"
        }
    }
}

@MainActor
final class MainWindowNavigation: ObservableObject {
    private let settings: SettingsStore
    private let defaults = UserDefaults.standard
    private let preferenceKey = "BlurtMainWindowPage"
    fileprivate var openWindow: OpenWindowAction?
    @Published var page: MainWindowPage {
        didSet { defaults.set(page.rawValue, forKey: preferenceKey) }
    }

    init(settings: SettingsStore) {
        self.settings = settings
        page = defaults.string(forKey: preferenceKey).flatMap(MainWindowPage.init(rawValue:)) ?? .home
    }

    func open(_ page: MainWindowPage? = nil) {
        if let page, page != self.page { self.page = page }
        openWindow?(id: MainWindow.id)
        NSApp.activate()
    }

    func reopen() -> Bool {
        guard let openWindow else { return false }
        openWindow(id: settings.preferences.onboarded ? MainWindow.id : "welcome")
        NSApp.activate()
        return true
    }
}

// Keep a scene action available for the Dock and meeting controls after a window closes.
struct RegisterWindowAction: ViewModifier {
    let navigation: MainWindowNavigation
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear { navigation.openWindow = openWindow }
    }
}

@MainActor
struct MainWindow: View {
    static let id = "main"
    @ObservedObject var navigation: MainWindowNavigation
    let controller: DictationController
    let meetings: MeetingController

    var body: some View {
        NavigationSplitView {
            List(MainWindowPage.allCases, selection: Binding(
                get: { Optional(navigation.page) },
                set: { if let page = $0 { navigation.page = page } }
            )) { page in
                Label(page.label, systemImage: page.symbol).tag(page)
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    Divider()
                    SettingsLink {
                        Label("Settings", systemImage: "gear")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(12)
                }
            }
            .navigationSplitViewColumnWidth(min: 155, ideal: 180, max: 220)
        } detail: {
            switch navigation.page {
            case .home: DictationHome(controller: controller, store: controller.settings, history: controller.history)
            case .history: HistoryView(controller: controller)
            case .dictionary: DictionaryPage(store: controller.settings)
            case .snippets: SnippetsPage(store: controller.settings)
            case .style: StylePage(store: controller.settings)
            case .meetings: MeetingsView(controller: meetings, settings: controller.settings)
            }
        }
        .frame(minWidth: 900, minHeight: 600)
    }
}

struct DictationStats {
    let totalWords: Int
    let wordsThisWeek: Int
    let wordsPerMinute: Double?
    let dayStreak: Int

    init(items: [HistoryItem], now: Date, calendar: Calendar) {
        let today = calendar.startOfDay(for: now)
        let week = calendar.dateInterval(of: .weekOfYear, for: now)
        var total = 0
        var weekly = 0
        var spoken = 0
        var seconds = 0.0
        var days = Set<Date>()
        for item in items {
            let words = item.finalText.split(whereSeparator: \.isWhitespace).count
            total += words
            if item.date <= now, week?.contains(item.date) == true { weekly += words }
            days.insert(calendar.startOfDay(for: item.date))
            if item.audioSeconds.isFinite, item.audioSeconds > 0 {
                spoken += item.rawTranscript.split(whereSeparator: \.isWhitespace).count
                seconds += item.audioSeconds
            }
        }
        totalWords = total
        wordsThisWeek = weekly
        wordsPerMinute = seconds > 0 ? Double(spoken) * 60 / seconds : nil

        var streak = 0
        var day = days.contains(today) ? today : calendar.date(byAdding: .day, value: -1, to: today)
        while let current = day, days.contains(calendar.startOfDay(for: current)) {
            streak += 1
            day = calendar.date(byAdding: .day, value: -1, to: current)
        }
        dayStreak = streak
    }
}

@MainActor
private struct DictationHome: View {
    let controller: DictationController
    @ObservedObject var store: SettingsStore
    @ObservedObject var history: HistoryStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Welcome to Blurt").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Label("Hold \(hotkeyName) to dictate", systemImage: "mic")
                        .font(.title3).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 8) {
                    ModelStatus(controller: controller)
                    FnWarning(controller: controller)
                }
                Divider()
                TimelineView(.periodic(from: .now, by: 60)) { _ in
                    activity(now: .now, calendar: .current)
                }
            }
            .frame(maxWidth: 800, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
    }

    private var hotkeyName: String {
        switch store.preferences.settings.hotkey {
        case .fn: "fn"
        case .rightOption: "Right Option"
        case .rightCommand: "Right Command"
        default: "your dictation shortcut"
        }
    }

    private func activity(now: Date, calendar: Calendar) -> some View {
        let stats = DictationStats(items: history.items, now: now, calendar: calendar)
        let recent = Dictionary(grouping: history.items.prefix(20)) { calendar.startOfDay(for: $0.date) }
        return VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 20) {
                stat("Total words", stats.totalWords.formatted())
                stat("Words this week", stats.wordsThisWeek.formatted())
                if let wpm = stats.wordsPerMinute {
                    stat("Average WPM", wpm.formatted(.number.precision(.fractionLength(0))))
                }
                stat("Day streak", stats.dayStreak.formatted())
            }
            Divider()
            Text("Recent dictations").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if let error = history.error {
                Text(error).foregroundStyle(.secondary)
            } else if recent.isEmpty {
                Text("No saved dictations").foregroundStyle(.secondary)
            }
            ForEach(recent.keys.sorted(by: >), id: \.self) { day in
                VStack(alignment: .leading, spacing: 12) {
                    Text(dayTitle(day, now: now, calendar: calendar))
                        .font(.headline).accessibilityAddTraits(.isHeader)
                    ForEach(recent[day, default: []]) { item in
                        dictation(item)
                        Divider()
                    }
                }
            }
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(value).font(.title2.weight(.semibold)).monospacedDigit()
            Text(title).font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }

    private func dayTitle(_ day: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(day, inSameDayAs: yesterday) { return "Yesterday" }
        return day.formatted(date: .abbreviated, time: .omitted)
    }

    private func dictation(_ item: HistoryItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(item.date, style: .time)
                if let appName = item.appName { Text(appName) }
                Spacer()
                Button("Copy dictation", systemImage: "doc.on.doc") { controller.copy(item.finalText) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Copy dictation")
            }
            .font(.caption).foregroundStyle(.secondary)
            Text(item.finalText).textSelection(.enabled)
        }
    }
}

@MainActor
private struct StylePage: View {
    @ObservedObject var store: SettingsStore

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                ForEach(AppCategory.allCases, id: \.self) { category in
                    GroupBox {
                        let style = Binding(get: { store.preferences.settings.styles[category] ?? .formal },
                                            set: { store.preferences.settings.styles[category] = $0 })
                        VStack(alignment: .leading, spacing: 8) {
                            Picker(category.title, selection: style) {
                                Text("Formal").tag(WritingStyle.formal)
                                Text("Casual").tag(WritingStyle.casual)
                                Text("Very casual").tag(WritingStyle.veryCasual)
                            }.pickerStyle(.segmented)
                            Text(style.wrappedValue.example).foregroundStyle(.secondary)
                        }.padding(5)
                    } label: { Text(category.title) }
                }
            }.padding()
        }
    }
}

@MainActor
private struct DictionaryPage: View {
    @ObservedObject var store: SettingsStore

    var body: some View {
        Form {
            ForEach($store.preferences.dictionary) { $entry in
                Section {
                    TextField("Written form", text: $entry.written)
                    TextField("Spoken forms (comma separated)", text: Binding(
                        get: { entry.spokenForms.joined(separator: ",") },
                        set: { entry.spokenForms = $0.components(separatedBy: ",") }
                    ))
                    Button("Delete", role: .destructive) {
                        let id = entry.id
                        store.preferences.dictionary.removeAll { $0.id == id }
                    }
                }
            }
            Button("Add word") { store.preferences.dictionary.append(DictionaryEntry(written: "")) }
        }
        .formStyle(.grouped)
    }
}

@MainActor
private struct SnippetsPage: View {
    @ObservedObject var store: SettingsStore

    var body: some View {
        Form {
            ForEach($store.preferences.snippets) { $snippet in
                Section {
                    TextField("Spoken trigger", text: $snippet.trigger)
                    TextField("Insert text", text: $snippet.expansion, axis: .vertical)
                    Button("Delete", role: .destructive) {
                        let id = snippet.id
                        store.preferences.snippets.removeAll { $0.id == id }
                    }
                }
            }
            Button("Add snippet") { store.preferences.snippets.append(Snippet(trigger: "", expansion: "")) }
        }
        .formStyle(.grouped)
    }
}

private extension AppCategory {
    var title: String {
        switch self {
        case .personalMessage: "Personal messages"
        case .workMessage: "Work messages"
        case .email: "Email"
        case .code: "Code"
        case .document: "Documents"
        case .other: "Other apps"
        }
    }
}

private extension WritingStyle {
    var example: String {
        switch self {
        case .formal: "I can send the revised draft this afternoon."
        case .casual: "I can send the new draft this afternoon"
        case .veryCasual: "can send the draft this afternoon"
        }
    }
}
