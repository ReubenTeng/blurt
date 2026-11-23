import AppKit
import BlurtCore
import SwiftUI

@main
@MainActor
struct Blurt: App {
    @StateObject private var controller: DictationController
    @NSApplicationDelegateAdaptor(AppLauncher.self) private var launcher
    @StateObject private var meetings: MeetingController
    private let meetingsWindow: MeetingsWindow
    private let navigation: MainWindowNavigation
    private let showWelcome: Bool

    init() {
        if CommandLine.arguments.contains("--selftest") {
            Task { exit(await AppLogicTests.run() ? 0 : 1) }
            dispatchMain()
        }
        let settings = SettingsStore()
        let environment = AppEnvironment.live(settings: settings.preferences.settings)
        let controller = DictationController(environment: environment, settings: settings, history: HistoryStore())
        let meetings = MeetingController(environment: environment)
        let navigation = MainWindowNavigation(settings: settings)
        let meetingsWindow = MeetingsWindow(controller: meetings, settings: settings, navigation: navigation)
        _meetings = StateObject(wrappedValue: meetings)
        self.meetingsWindow = meetingsWindow
        self.navigation = navigation
        _controller = StateObject(wrappedValue: controller)
        showWelcome = !settings.preferences.onboarded
        launcher.startupController = controller
        launcher.meetings = meetings
        launcher.meetingsWindow = meetingsWindow
        launcher.navigation = navigation
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent(controller: controller, meetings: meetings, meetingsWindow: meetingsWindow,
                        navigation: navigation)
        } label: {
            Image(systemName: controller.phase == .recording ? "mic.fill" : "waveform")
                .accessibilityLabel("Blurt")

        }
        Window("Welcome to Blurt", id: "welcome") {
            Onboarding(controller: controller)
                .modifier(RegisterWindowAction(navigation: navigation))
        }
        .defaultPosition(.center)
        .defaultLaunchBehavior(showWelcome ? .presented : .suppressed)
        .restorationBehavior(.disabled)
        Window("Blurt", id: MainWindow.id) {
            MainWindow(navigation: navigation, controller: controller, meetings: meetings)
                .modifier(RegisterWindowAction(navigation: navigation))
        }
        .defaultSize(width: 1120, height: 700)
        .defaultPosition(.center)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(showWelcome ? .suppressed : .presented)
        .restorationBehavior(.disabled)
        Settings {
            PreferencesView(store: controller.settings, controller: controller, meetings: meetings)
        }
    }

}

@MainActor
final class AppLauncher: NSObject, NSApplicationDelegate {
    var startupController: DictationController?
    private var dictationBar: DictationBar?
    var meetings: MeetingController?
    var meetingsWindow: MeetingsWindow?
    private var meetingPanels: MeetingPanels?
    var navigation: MainWindowNavigation?

    func applicationWillTerminate(_ notification: Notification) { meetings?.flush() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if flag && sender.windows.contains(where: { !($0 is NSPanel) && ($0.isVisible || $0.isMiniaturized) }) {
            return true
        }
        return navigation?.reopen() != true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        guard let controller = startupController else { return }
        if let meetings, let meetingsWindow {
            meetingPanels = MeetingPanels(controller: meetings, window: meetingsWindow)
            meetings.observeDetector()
        }
        dictationBar = DictationBar(controller: controller) { [weak meetingPanels] in meetingPanels?.indicatorFrame }
        controller.start()
        if !controller.settings.preferences.onboarded { NSApp.activate() }
        startupController = nil
    }
}

@MainActor
private struct MenuContent: View {
    @ObservedObject var controller: DictationController
    @ObservedObject var meetings: MeetingController
    let meetingsWindow: MeetingsWindow
    let navigation: MainWindowNavigation
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open Blurt") { navigation.open() }
        Divider()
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
        if meetings.capturing {
            Button("Stop meeting (\(meetingTime(meetings.elapsed)))") { Task { await meetings.stop() } }
        } else {
            Button("Start meeting notes") { meetingsWindow.start() }
                .disabled(meetings.busy || meetings.permissionSheet)
        }
        Button("Open Meetings…") { meetingsWindow.open() }
        if !meetings.meetings.isEmpty {
            Menu("Recent meetings") {
                ForEach(meetings.meetings.prefix(5)) { meeting in
                    Button(meeting.displayTitle) { meetingsWindow.open(meeting.id) }
                }
            }
        }
        Divider()
        Button("History…") { navigation.open(.history) }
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
