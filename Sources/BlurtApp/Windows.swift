import BlurtCore
import ServiceManagement
import SwiftUI

@MainActor
struct Onboarding: View {
    @ObservedObject var controller: DictationController
    @ObservedObject private var store: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var practice = ""
    @State private var page = 0

    init(controller: DictationController) {
        self.controller = controller
        store = controller.settings
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Image(systemName: "waveform").font(.system(size: 38, weight: .medium)).foregroundStyle(.mint)
            switch page {
            case 0:
                Text("Welcome to Blurt").font(.largeTitle.bold())
                Text("Say it. It's typed. Nothing leaves your Mac.").font(.title3)
            case 1:
                Text("Permissions").font(.largeTitle.bold())
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    ForEach(Permission.allCases, id: \.self) { permission in
                        let status = controller.environment.permissions.detailedStatus(permission)
                        let granted = status == .granted
                        HStack {
                            Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(granted ? .green : .secondary)
                            Text(permission.title)
                            Spacer()
                            if granted {
                                Text("Allowed")
                            } else if status == .notDetermined {
                                Button("Allow…") { Task { await controller.environment.permissions.request(permission) } }
                            } else {
                                Button("Open System Settings…") {
                                    controller.environment.permissions.openSystemSettings(for: permission)
                                }
                            }
                        }
                    }
                }
                FnWarning(controller: controller)
            case 2:
                Text("Prepare the models").font(.largeTitle.bold())
                ModelStatus(controller: controller)
            default:
                Text("Try dictation").font(.largeTitle.bold())
                TextField("Your practice text appears here", text: $practice)
                Button(controller.phase == .recording ? "Stop practice" : "Start practice") {
                    controller.practice()
                }
                .keyboardShortcut(.space, modifiers: [.command])
            }
            Spacer()
            HStack {
                if page > 0 { Button("Back") { page -= 1 } }
                Spacer()
                Button(page == 3 ? "Done" : "Continue") {
                    if page == 3 {
                        store.preferences.onboarded = true
                        controller.start()
                        dismiss()
                    } else { page += 1 }
                }.buttonStyle(.borderedProminent)
            }
        }
        .padding(30)
        .frame(width: 520, height: 405)
        .onChange(of: controller.practiceText) { _, value in practice = value }
        .onExitCommand { controller.handle(.cancel) }
    }
}

@MainActor
private struct ModelStatus: View {
    @ObservedObject var controller: DictationController

    var body: some View {
        if let progress = controller.modelProgress {
            ProgressView("Preparing models", value: progress)
        } else {
            Text(controller.modelsReady ? "Models ready" : "Prepare the speech and cleanup models.")
            Button(controller.modelsReady ? "Prepare again" : "Prepare models") {
                Task { await controller.prepareModels() }
            }
        }
        if let notice = controller.notice { Text(notice).foregroundStyle(.secondary) }
    }
}

@MainActor
struct PreferencesView: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var controller: DictationController
    @ObservedObject var meetings: MeetingController
    @State private var loginError: String?

    var body: some View {
        TabView {
            Form {
                Picker("Hotkey", selection: Binding(
                    get: { hotkeyChoices.firstIndex(of: store.preferences.settings.hotkey) ?? 3 },
                    set: { index in
                        if hotkeyChoices.indices.contains(index) {
                            store.preferences.settings.hotkey = hotkeyChoices[index]
                        }
                    }
                )) {
                    Text("Fn").tag(0)
                    Text("Right Option").tag(1)
                    Text("Right Command").tag(2)
                    if case .custom = store.preferences.settings.hotkey { Text("Custom").tag(3) }
                }
                Picker("Microphone", selection: $store.preferences.settings.inputDeviceUID) {
                    Text("System default").tag(nil as String?)
                    ForEach(controller.environment.devices) { Text($0.name).tag(Optional($0.id)) }
                    if let uid = store.preferences.settings.inputDeviceUID,
                       !controller.environment.devices.contains(where: { $0.id == uid }) {
                        Text("Unavailable").tag(Optional(uid))
                    }
                }
                Toggle("Show dictation bar when idle", isOn: $store.preferences.settings.showDictationBar)
                Toggle("Play recording sounds", isOn: $store.preferences.settings.playSounds)
                Toggle("Save dictation history", isOn: $store.preferences.settings.saveHistory)
                Toggle("Launch at login", isOn: Binding(
                    get: { store.preferences.settings.launchAtLogin },
                    set: { setLogin($0) }
                ))
                if let loginError { Text(loginError).foregroundStyle(.secondary) }
            }.tabItem { Label("General", systemImage: "gear") }
            Form {
                Picker("Speech recognition", selection: $store.preferences.settings.asrModelID) {
                    Text("Parakeet TDT v3").tag("parakeet-tdt-0.6b-v3")
                    Text("Whisper large-v3-turbo").tag("whisper-large-v3-turbo")
                }
                Toggle("Clean up dictated text", isOn: $store.preferences.settings.cleanupEnabled)
                Picker("Cleanup model", selection: $store.preferences.settings.cleanupModelID) {
                    Text("Qwen3 4B").tag("qwen3-4b-instruct-q4km")
                    Text("Qwen3 1.7B (faster)").tag("qwen3-1.7b-q4km")
                    Text("Apple Foundation Models").tag("apple-foundation")
                }
                ModelStatus(controller: controller)
            }.tabItem { Label("Models", systemImage: "cpu") }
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
            }.tabItem { Label("Style", systemImage: "textformat") }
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
            }.tabItem { Label("Dictionary", systemImage: "book") }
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
            }.tabItem { Label("Snippets", systemImage: "text.badge.plus") }
            MeetingPreferencesView(controller: meetings).tabItem { Label("Meetings", systemImage: "text.bubble") }
        }
        .formStyle(.grouped)
        .frame(width: 570, height: 440)
        .onAppear {
            let status = SMAppService.mainApp.status
            store.preferences.settings.launchAtLogin = status == .enabled || status == .requiresApproval
        }
    }

    private let hotkeyChoices: [HotkeyBinding] = [.fn, .rightOption, .rightCommand]

    private func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            store.preferences.settings.launchAtLogin = enabled
            loginError = nil
        } catch { loginError = error.localizedDescription }
    }
}

@MainActor
struct HistoryView: View {
    @ObservedObject var history: HistoryStore
    @ObservedObject private var controller: DictationController

    init(controller: DictationController) {
        self.controller = controller
        history = controller.history
    }
    @State private var search = ""
    @State private var raw = false
    @State private var confirmClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Search history", text: $search)
                Toggle("Raw transcript", isOn: $raw)
                Button("Clear all…") { confirmClear = true }.disabled(history.items.isEmpty)
            }.padding([.horizontal, .top])
            Text("p50 \(history.percentile(0.5) * 1000, specifier: "%.0f") ms · p95 \(history.percentile(0.95) * 1000, specifier: "%.0f") ms · \(history.wordsPerMinuteSaved, specifier: "%.0f") extra words/min vs typing at 40")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary).padding(.horizontal)
            if let timing = controller.lastTiming ?? history.items.first?.timing {
                DisclosureGroup("Last dictation timing") {
                    Text("Release to ASR \(timing.asrSeconds * 1000, specifier: "%.0f") ms · Cleanup \(timing.cleanupSeconds * 1000, specifier: "%.0f") ms · Delivery \(timing.insertionSeconds * 1000, specifier: "%.0f") ms")
                        .font(.caption.monospacedDigit())
                }.padding(.horizontal)
            }
            if let error = history.error { Text(error).padding(.horizontal) }
            List(history.items.filter { item in
                search.isEmpty || item.rawTranscript.localizedStandardContains(search)
                    || item.finalText.localizedStandardContains(search)
                    || item.appName?.localizedStandardContains(search) == true
            }) { item in
                let text = raw ? item.rawTranscript : item.finalText
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(item.appName ?? "Dictation")
                        Text(item.date, format: .dateTime.month().day().hour().minute())
                        Spacer()
                        Button("Copy") { controller.copy(text) }
                        Button("Delete", role: .destructive) { history.delete(item.id) }
                    }.font(.caption).foregroundStyle(.secondary).buttonStyle(.borderless)
                    Text(text).textSelection(.enabled)
                    if let timing = item.timing {
                        Text("Release to ASR \(timing.asrSeconds * 1000, specifier: "%.0f") ms · Cleanup \(timing.cleanupSeconds * 1000, specifier: "%.0f") ms · Delivery \(timing.insertionSeconds * 1000, specifier: "%.0f") ms")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 4)
            }
            .overlay {
                if history.items.isEmpty { ContentUnavailableView("No dictations yet", systemImage: "clock") }
            }
        }
        .frame(minWidth: 620, minHeight: 350)
        .confirmationDialog("Delete all dictation history?", isPresented: $confirmClear) {
            Button("Delete all", role: .destructive) { history.clear() }
        }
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

@MainActor
struct FnWarning: View {
    @ObservedObject var controller: DictationController
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        Group {
            if controller.showFnWarning {
                Text("Set the Globe key action to Do Nothing to use Fn for dictation.")
                Button("Open Keyboard Settings…") { controller.openKeyboardSettings() }
                Button("Dismiss Fn Warning") { controller.dismissFnWarning() }
            }
        }
        .onAppear { controller.refreshFnWarning() }
        .onChange(of: activeState) { controller.refreshFnWarning() }
    }
}
