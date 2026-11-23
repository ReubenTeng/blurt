import AppKit
import Combine
import SwiftUI

@MainActor
final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class DictationBarHost: NSHostingView<DictationBarContent> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class DictationBar {
    private let panel: HUDPanel
    private let content = DictationBarState()
    private let meetingIndicator: () -> NSRect?
    private var observers = Set<AnyCancellable>()
    private var noticeTask: Task<Void, Never>?
    private var resizeTask: Task<Void, Never>?
    private var phase = DictationController.Phase.idle
    private var notice: String?
    private var showIdle = true
    private var screenFrame = NSRect.zero
    private var visibleFrame = NSRect.zero
    private var indicatorFrame: NSRect?
    private var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    init(controller: DictationController, meetingIndicator: @escaping () -> NSRect?) {
        self.meetingIndicator = meetingIndicator
        panel = HUDPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: false)
        panel.title = "Dictation bar"
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.acceptsMouseMovedEvents = true
        panel.hidesOnDeactivate = false
        let host = DictationBarHost(rootView: DictationBarContent(controller: controller,
                                                                settings: controller.settings, state: content))
        host.sizingOptions = []
        panel.contentView = host

        controller.settings.$preferences.map(\.settings.showDictationBar).removeDuplicates().sink { [weak self] show in
            self?.showIdle = show
            self?.refresh()
        }.store(in: &observers)
        controller.$phase.sink { [weak self] phase in
            self?.phase = phase
            self?.refresh()
        }.store(in: &observers)
        controller.$notice.sink { [weak self] notice in self?.showNotice(notice) }.store(in: &observers)

        let workspace = NSWorkspace.shared.notificationCenter
        Publishers.Merge3(
            NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification).map { _ in () },
            workspace.publisher(for: NSWorkspace.activeSpaceDidChangeNotification).map { _ in () },
            Timer.publish(every: 0.2, on: .main, in: .common).autoconnect().map { _ in () }
        ).sink { [weak self] in self?.refresh(updateScreen: true) }.store(in: &observers)
        workspace.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .sink { [weak self] _ in
                self?.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                self?.refresh()
            }.store(in: &observers)
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] _ in
            if let self, panel.isVisible { refresh() }
        }) {
            AnyCancellable { NSEvent.removeMonitor(monitor) }.store(in: &observers)
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] event in
            if let self, panel.isVisible { refresh() }
            return event
        }) {
            AnyCancellable { NSEvent.removeMonitor(monitor) }.store(in: &observers)
        }
    }

    private func showNotice(_ message: String?) {
        noticeTask?.cancel()
        notice = message
        refresh()
        guard message != nil else { return }
        noticeTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(3))
                self?.showNotice(nil)
            } catch {}
        }
    }

    private func refresh(updateScreen: Bool = false) {
        let pointer = NSEvent.mouseLocation
        if updateScreen || !screenFrame.contains(pointer) {
            let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
            screenFrame = screen?.frame ?? .zero
            visibleFrame = screen?.visibleFrame ?? .zero
            indicatorFrame = meetingIndicator()
        }

        let next: DictationBarPresentation
        if let notice {
            next = .notice(notice)
        } else if phase == .recording {
            next = .recording
        } else if phase != .idle {
            next = .processing(phase)
        } else if showIdle {
            let hoverFrame = content.presentation == .hover
                ? panel.frame
                : Self.frame(for: DictationBarPresentation.idle.size, in: visibleFrame, avoiding: indicatorFrame)
            next = Self.contains(pointer, in: hoverFrame) ? .hover : .idle
        } else {
            next = .hidden
        }

        let previous = content.presentation
        if previous != next || (resizeTask != nil && reduceMotion) {
            resizeTask?.cancel()
            resizeTask = nil
            content.presentation = next
            if !reduceMotion && ((previous == .idle && next == .hover) || (previous == .hover && next == .idle)) {
                animateSize(to: next.size)
            }
        }
        guard next != .hidden, !visibleFrame.isEmpty else {
            if panel.isVisible { panel.orderOut(nil) }
            return
        }
        place(size: resizeTask == nil ? next.size : panel.frame.size, pointer: pointer)
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func animateSize(to size: NSSize) {
        let start = panel.frame.size
        let spring = Spring(duration: 0.28, bounce: 0.12)
        let started = ProcessInfo.processInfo.systemUptime
        resizeTask = Task { [weak self] in
            while !Task.isCancelled, let self {
                let elapsed = ProcessInfo.processInfo.systemUptime - started
                if elapsed >= spring.settlingDuration {
                    place(size: size, pointer: NSEvent.mouseLocation)
                    resizeTask = nil
                    return
                }
                let progress = spring.value(target: 1.0, time: elapsed)
                let width = start.width + (size.width - start.width) * progress
                let height = start.height + (size.height - start.height) * progress
                place(size: NSSize(width: max(40, width), height: max(8, height)), pointer: NSEvent.mouseLocation)
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private func place(size: NSSize, pointer: NSPoint) {
        let frame = Self.frame(for: size, in: visibleFrame, avoiding: indicatorFrame)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        let ignoreMouse = !content.presentation.acceptsClicks || !Self.contains(pointer, in: frame)
        if panel.ignoresMouseEvents != ignoreMouse { panel.ignoresMouseEvents = ignoreMouse }
    }

    static func frame(for size: NSSize, in visible: NSRect, avoiding indicator: NSRect? = nil) -> NSRect {
        let width = min(size.width, max(0, visible.width - 16))
        var frame = NSRect(x: visible.midX - width / 2, y: visible.minY + 10, width: width, height: size.height)
        if let indicator, frame.intersects(indicator.insetBy(dx: -8, dy: -8)) {
            frame.origin.y = indicator.maxY + 8
        }
        return frame
    }

    static func contains(_ point: NSPoint, in frame: NSRect) -> Bool {
        guard frame.contains(point) else { return false }
        let radius = min(frame.width, frame.height) / 2
        let centerX = min(max(point.x, frame.minX + radius), frame.maxX - radius)
        let centerY = min(max(point.y, frame.minY + radius), frame.maxY - radius)
        return hypot(point.x - centerX, point.y - centerY) <= radius
    }
}

private enum DictationBarPresentation: Equatable {
    case hidden, idle, hover, recording, processing(DictationController.Phase), notice(String)

    var size: NSSize {
        switch self {
        case .hidden: .zero
        case .idle: NSSize(width: 40, height: 8)
        case .hover: NSSize(width: 264, height: 32)
        case .recording: NSSize(width: 338, height: 38)
        case .processing: NSSize(width: 142, height: 32)
        case .notice: NSSize(width: 366, height: 44)
        }
    }

    var acceptsClicks: Bool { self == .idle || self == .hover || self == .recording }
}

@MainActor
private final class DictationBarState: ObservableObject {
    @Published var presentation = DictationBarPresentation.hidden
}

@MainActor
private struct DictationBarContent: View {
    @ObservedObject var controller: DictationController
    @ObservedObject var settings: SettingsStore
    @ObservedObject var state: DictationBarState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let capsule = Capsule(style: .circular)

    var body: some View {
        Group {
            switch state.presentation {
            case .hidden: EmptyView()
            case .idle, .hover:
                Button(action: controller.toggleHandsFreeFromBar) {
                    Color.clear.overlay {
                        Text(hint)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .opacity(state.presentation == .hover ? 1 : 0)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: state.presentation == .hover)
                            .allowsHitTesting(false)
                    }.contentShape(capsule)
                }
                .accessibilityLabel("Start hands-free dictation")
                .accessibilityHint(hint)
            case .recording: recording
            case .processing(let phase): processing(phase)
            case .notice(let message):
                HStack(spacing: 8) {
                    Image(systemName: message == "Cancelled" ? "xmark" : "exclamationmark.circle")
                        .accessibilityHidden(true)
                    Text(message).lineLimit(2)
                }.padding(.horizontal, 14)
            }
        }
        .buttonStyle(.plain)
        .font(.callout.weight(.medium))
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(state.presentation == .idle ? 0.66 : 0.86), in: capsule)
        .clipShape(capsule)
        .overlay { capsule.strokeBorder(.white.opacity(0.22), lineWidth: 0.5).allowsHitTesting(false) }
    }

    private var hint: String {
        switch settings.preferences.settings.hotkey {
        case .fn: "Click or hold Fn to dictate"
        case .rightOption: "Click or hold Right Option to dictate"
        case .rightCommand: "Click or hold Right Command to dictate"
        case .custom: "Click or hold your hotkey to dictate"
        }
    }

    private var recording: some View {
        HStack(spacing: 8) {
            if controller.isHandsFree {
                Button(action: controller.toggleHandsFreeFromBar) {
                    HStack(spacing: 8) {
                        recordingStatus
                        Image(systemName: "stop.fill").frame(width: 26, height: 28)
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Finish dictation")
                .accessibilityValue(transcript)
                Button { controller.handle(.cancel) } label: {
                    Image(systemName: "xmark").frame(width: 26, height: 28).contentShape(Rectangle())
                }.accessibilityLabel("Cancel dictation")
            } else {
                recordingStatus
            }
        }.padding(.horizontal, 12)
    }

    private var transcript: String { controller.partial.isEmpty ? "Listening" : controller.partial }

    private var recordingStatus: some View {
        HStack(spacing: 8) {
            Image(systemName: "mic.fill").foregroundStyle(.mint).accessibilityHidden(true)
            HStack(spacing: 2) {
                ForEach(0..<24) { index in
                    let offset = index + controller.levels.count - 24
                    let level = offset >= 0 ? controller.levels[offset] : 0
                    Capsule().fill(.mint).frame(width: 2, height: 3 + CGFloat(level) * 20)
                }
            }
            .animation(reduceMotion ? nil : .linear(duration: 0.06), value: controller.levels)
            .accessibilityHidden(true)
            Text(transcript)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func processing(_ phase: DictationController.Phase) -> some View {
        HStack(spacing: 8) {
            if reduceMotion {
                dots(at: nil)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 20)) { timeline in
                    dots(at: timeline.date.timeIntervalSinceReferenceDate)
                }
            }
            Text(phase.rawValue.capitalized)
        }
    }

    private func dots(at time: TimeInterval?) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<3) { index in
                Circle().fill(.mint.opacity(time.map { 0.65 + 0.35 * cos($0 * 6 - Double(index)) } ?? 0.65))
                    .frame(width: 3, height: 3)
            }
        }.accessibilityHidden(true)
    }
}
