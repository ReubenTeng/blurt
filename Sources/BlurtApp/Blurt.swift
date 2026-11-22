import AppKit
import BlurtCore
import SwiftUI

@main
@MainActor
struct Blurt: App {
    @StateObject private var controller: DictationController
    @NSApplicationDelegateAdaptor(AppLauncher.self) private var launcher
    private let showWelcome: Bool

    init() {
        if CommandLine.arguments.contains("--selftest") {
            Task { exit(await AppLogicTests.run() ? 0 : 1) }
            dispatchMain()
        }
        let settings = SettingsStore()
        let controller = DictationController(
            environment: .live(settings: settings.preferences.settings), settings: settings, history: HistoryStore()
        )
        _controller = StateObject(wrappedValue: controller)
        showWelcome = !settings.preferences.onboarded
        launcher.startupController = controller
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent(controller: controller)
        } label: {
            Image(systemName: controller.phase == .recording ? "mic.fill" : "waveform")
                .accessibilityLabel("Blurt")

        }
        Window("Welcome to Blurt", id: "welcome") {
            Onboarding(controller: controller)
        }
        .defaultPosition(.center)
        .defaultLaunchBehavior(showWelcome ? .presented : .suppressed)
        Window("Blurt History", id: "history") {
            HistoryView(controller: controller)
        }
        .defaultLaunchBehavior(.suppressed)
        Settings {
            PreferencesView(store: controller.settings, controller: controller)
        }
    }

}

@MainActor
final class AppLauncher: NSObject, NSApplicationDelegate {
    var startupController: DictationController?
    private var hud: DictationHUD?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let controller = startupController else { return }
        hud = DictationHUD(controller: controller)
        controller.start()
        if !controller.settings.preferences.onboarded { NSApp.activate() }
        startupController = nil
    }
}

@MainActor
private struct MenuContent: View {
    @ObservedObject var controller: DictationController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(controller.phase.rawValue.capitalized)
        if let progress = controller.modelProgress {
            Text("Preparing models \(progress, format: .percent.precision(.fractionLength(0)))")
        } else if !controller.modelsReady {
            Button("Download or load models") { Task { await controller.prepareModels() } }
                .disabled(controller.phase != .idle)
        }
        FnWarning(controller: controller)
        if !controller.lastTranscript.isEmpty {
            Button(String(controller.lastTranscript.prefix(70))) { controller.copy(controller.lastTranscript) }
                .help("Copy last transcript")
        }
        Divider()
        Button("History…") { show("history") }
        SettingsLink { Text("Settings…") }
            .keyboardShortcut(",")
        Button("Welcome…") { show("welcome") }
        Divider()
        Button("Quit Blurt") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    private func show(_ id: String) {
        openWindow(id: id)
        NSApp.activate()
    }
}
