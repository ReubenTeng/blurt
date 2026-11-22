import AppKit
import Combine
import SwiftUI

@MainActor
private final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class DictationHUD {
    private let panel: NSPanel
    private var observer: AnyCancellable?
    private var hideTask: Task<Void, Never>?

    init(controller: DictationController) {
        panel = HUDPanel(contentRect: NSRect(x: 0, y: 0, width: 390, height: 72),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.contentView = NSHostingView(rootView: HUDContent(controller: controller))
        observer = controller.$phase.combineLatest(controller.$notice).sink { [weak self] phase, notice in
            self?.update(phase: phase, notice: notice)
        }
    }

    private func update(phase: DictationController.Phase, notice: String?) {
        hideTask?.cancel()
        guard phase != .idle || notice != nil else { panel.orderOut(nil); return }
        if !panel.isVisible {
            let pointer = NSEvent.mouseLocation
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main {
                let frame = screen.visibleFrame
                panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.minY + 48))
            }
            panel.orderFrontRegardless()
        }
        if phase == .idle {
            hideTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(3)); self?.panel.orderOut(nil) }
                catch {}
            }
        }
    }
}

@MainActor
private struct HUDContent: View {
    @ObservedObject var controller: DictationController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 12) {
            if let notice = controller.notice {
                Image(systemName: notice == "Cancelled" ? "xmark" : "exclamationmark.circle")
                Text(notice).lineLimit(2)
            } else if controller.phase == .recording {
                Image(systemName: "mic.fill").foregroundStyle(.mint)
                HStack(spacing: 2) {
                    ForEach(0..<24) { index in
                        let offset = index + controller.levels.count - 24
                        let level = offset >= 0 ? controller.levels[offset] : 0
                        Capsule().fill(.mint).frame(width: 2, height: 3 + CGFloat(level) * 20)
                    }
                }
                .animation(reduceMotion ? nil : .linear(duration: 0.06), value: controller.levels)
                Text(controller.partial.isEmpty ? "Listening" : controller.partial)
                    .lineLimit(2)
            } else {
                ProgressView().controlSize(.small)
                let label = Text(controller.phase.rawValue.capitalized)
                if reduceMotion {
                    label
                } else {
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                        let position = timeline.date.timeIntervalSinceReferenceDate
                            .truncatingRemainder(dividingBy: 1.4) / 1.4
                        label.overlay {
                            GeometryReader { geometry in
                                LinearGradient(colors: [.clear, .mint.opacity(0.8), .clear],
                                               startPoint: .leading, endPoint: .trailing)
                                    .frame(width: geometry.size.width * 0.6)
                                    .offset(x: geometry.size.width * (position * 1.6 - 0.6))
                            }.mask(label).accessibilityHidden(true)
                        }
                    }
                }
            }
        }
        .font(.callout.weight(.medium))
        .padding(.horizontal, 18)
        .frame(minHeight: 44)
        .background(.regularMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(.primary.opacity(0.12)) }
        .shadow(color: .black.opacity(0.18), radius: 7, y: 3)
        .padding(10)
        .frame(width: 390, height: 72)
    }
}
