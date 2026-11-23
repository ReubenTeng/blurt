import AppKit
import BlurtCore
import Combine
import SwiftUI

@MainActor
private final class MeetingPanelContent<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class MeetingPanels {
    private let indicator = makePanel(width: 142, height: 52)
    private let prompt = makePanel(width: 355, height: 100)
    private var phaseObserver: AnyCancellable?
    private var detectionObserver: AnyCancellable?
    var indicatorFrame: NSRect? { indicator.isVisible ? indicator.frame : nil }

    init(controller: MeetingController, window: MeetingsWindow) {
        indicator.contentView = MeetingPanelContent(rootView: MeetingIndicator(controller: controller, window: window))
        phaseObserver = controller.$phase.sink { [weak self] phase in
            guard let self else { return }
            if phase == .recording || phase == .paused {
                self.show(self.indicator, top: false)
            } else {
                self.indicator.orderOut(nil)
            }
        }
        detectionObserver = controller.$detection.sink { [weak self, weak controller, weak window] detection in
            guard let self, let controller, let window else { return }
            guard let detection else { self.prompt.orderOut(nil); return }
            self.prompt.contentView = MeetingPanelContent(rootView: MeetingPrompt(detection: detection,
                                                                            controller: controller, window: window))
            self.show(self.prompt, top: true)
        }
    }

    private static func makePanel(width: CGFloat, height: CGFloat) -> NSPanel {
        let panel = HUDPanel(contentRect: .init(x: 0, y: 0, width: width, height: height),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        return panel
    }

    private func show(_ panel: NSPanel, top: Bool) {
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(.init(x: frame.maxX - panel.frame.width - 16,
                                       y: top ? frame.maxY - panel.frame.height - 12 : frame.minY + 24))
        }
        panel.orderFrontRegardless()
    }
}

@MainActor
private struct MeetingIndicator: View {
    @ObservedObject var controller: MeetingController
    let window: MeetingsWindow

    var body: some View {
        Button { window.open(controller.activeID) } label: {
            HStack(spacing: 8) {
                Circle().fill(controller.phase == .paused ? .orange : .red).frame(width: 8, height: 8)
                Text(meetingTime(controller.elapsed)).monospacedDigit()
                Image(systemName: controller.phase == .paused ? "pause.fill" : "text.bubble")
                    .foregroundStyle(.secondary)
            }.padding(.horizontal, 14).padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .overlay { Capsule().strokeBorder(.primary.opacity(0.12)) }
                .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
        }.buttonStyle(.plain)
            .accessibilityLabel("Open current meeting")
            .frame(width: 142, height: 52)
    }
}

@MainActor
private struct MeetingPrompt: View {
    let detection: MeetingController.Detection
    let controller: MeetingController
    let window: MeetingsWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("\(detection.name) call detected — take notes?", systemImage: "text.bubble").font(.headline)
                .lineLimit(1)
            HStack {
                Button("Start") { window.start(detection) }.buttonStyle(.borderedProminent)
                Button("Not now") { controller.dismissDetection() }
                Button("Never for this app") { controller.dismissDetection(ignore: true) }
            }
        }.padding(12).frame(width: 335, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13))
            .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(.primary.opacity(0.12)) }
            .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
            .frame(width: 355, height: 100)
    }
}

@MainActor
struct MeetingPreferencesView: View {
    @ObservedObject var controller: MeetingController

    var body: some View {
        Form {
            Toggle("Detect calls", isOn: $controller.autoDetect)
            Toggle("Save meeting audio", isOn: $controller.saveAudio)
            Toggle("Remind me to tell participants", isOn: $controller.consentReminder)
            Picker("Default template", selection: $controller.defaultTemplate) {
                ForEach(BlurtCore.MeetingTemplate.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Picker("Summary model", selection: $controller.modelID) {
                Text("Qwen3 8B").tag("qwen3-8b-q4km")
                Text("Qwen3 4B Instruct").tag("qwen3-4b-instruct-q4km")
            }
            Section("Ignored apps") {
                if controller.ignoredApps.isEmpty { Text("None").foregroundStyle(.secondary) }
                ForEach(controller.ignoredApps, id: \.self) { app in
                    LabeledContent(app) {
                        Button("Allow detection") { controller.ignoredApps.removeAll { $0 == app } }
                    }
                }
            }
        }
    }
}
