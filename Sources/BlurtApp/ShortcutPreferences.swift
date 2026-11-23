import AppKit
import BlurtCore
import BlurtSystem
import SwiftUI

@MainActor
struct ShortcutPreferences: View {
    private enum Slot: String, CaseIterable {
        case dictation = "Dictation"
        case handsFree = "Hands-free toggle"
        case command = "Command mode"
    }

    private struct Recording {
        let slot: Slot
        let window: ObjectIdentifier?
        var modifiers: HotkeyModifierState
        var chord: Set<HotkeyModifier> = []
        var keyBinding: HotkeyBinding?
    }

    @ObservedObject var store: SettingsStore
    let controller: DictationController
    @State private var recording: Recording?
    @State private var monitor: Any?
    @State private var message: String?

    var body: some View {
        Section("Shortcuts") {
            ForEach(Slot.allCases, id: \.self) { slot in
                LabeledContent(slot.rawValue) {
                    HStack {
                        Text(recording?.slot == slot ? "Press a shortcut…" : label(for: slot))
                            .foregroundStyle(.secondary)
                        if recording?.slot == slot {
                            Button("Cancel") { stopRecording() }
                        } else {
                            Button("Record shortcut") { startRecording(slot) }
                                .accessibilityLabel("Record \(slot.rawValue) shortcut")
                                .disabled(recording != nil)
                            if slot != .dictation, binding(for: slot) != nil {
                                Button("Clear") { save(nil, for: slot) }
                                    .accessibilityLabel("Clear \(slot.rawValue) shortcut")
                                    .disabled(recording != nil)
                            }
                        }
                    }
                }
            }
            HStack {
                ForEach([HotkeyBinding.fn, .rightOption, .rightCommand], id: \.self) { preset in
                    Button(preset.displayName) { save(preset, for: .dictation) }
                }
                Spacer()
                Button("Reset to default (fn)") { save(.fn, for: .dictation) }
            }
            .disabled(recording != nil)
            if let message {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        }
        .onDisappear { stopRecording() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
            guard let window = notification.object as? NSWindow,
                  recording?.window == ObjectIdentifier(window) else { return }
            stopRecording()
        }
    }

    private func binding(for slot: Slot) -> HotkeyBinding? {
        let settings = store.preferences.settings
        switch slot {
        case .dictation: return settings.hotkey
        case .handsFree: return settings.handsFreeHotkey
        case .command: return settings.commandHotkey
        }
    }

    private func label(for slot: Slot) -> String {
        if let binding = binding(for: slot) { return binding.displayName }
        let dictation = store.preferences.settings.hotkey
        switch slot {
        case .dictation: return dictation.displayName
        case .handsFree: return dictation.keyCode == nil ? "Double-tap or add Space" : "Double-tap"
        case .command: return dictation.modifierFlags.contains(.maskControl) ? "Off" : "Add Control"
        }
    }

    private func save(_ binding: HotkeyBinding?, for slot: Slot) {
        if let binding, let other = Slot.allCases.first(where: { $0 != slot && self.binding(for: $0) == binding }) {
            message = "\(other.rawValue) already uses \(binding.displayName)."
            return
        }
        switch slot {
        case .dictation: store.preferences.settings.hotkey = binding ?? .fn
        case .handsFree: store.preferences.settings.handsFreeHotkey = binding
        case .command: store.preferences.settings.commandHotkey = binding
        }
        message = nil
    }

    private func startRecording(_ slot: Slot) {
        controller.setShortcutRecording(true)
        message = nil
        let flags = CGEventFlags(rawValue: UInt64(NSEvent.modifierFlags.rawValue))
        recording = Recording(slot: slot, window: NSApp.keyWindow.map(ObjectIdentifier.init),
                              modifiers: .init(flags: flags))
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp]) { event in
            capture(event)
        }
    }

    private func stopRecording() {
        guard recording != nil else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
        controller.setShortcutRecording(false)
    }

    private func capture(_ event: NSEvent) -> NSEvent? {
        guard var current = recording else { return event }
        switch event.type {
        case .flagsChanged:
            if let modifier = HotkeyModifier(rawValue: event.keyCode) {
                let wasHeld = current.modifiers.held.contains(modifier)
                let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
                current.modifiers.update(modifier, flags: flags)
                let held = current.modifiers.held
                if !wasHeld, held.contains(modifier), held.count > current.chord.count { current.chord = held }
                if current.keyBinding == nil, held.isEmpty, !current.chord.isEmpty {
                    save(HotkeyBinding(keyCode: nil, modifiers: current.chord), for: current.slot)
                    stopRecording()
                    return nil
                }
            }
        case .keyDown where !event.isARepeat:
            if event.keyCode == 53 {
                message = "Recording cancelled. Esc cannot be used as a shortcut."
                stopRecording()
                return nil
            }
            if current.keyBinding == nil {
                let held = current.modifiers.held
                if HotkeyBinding.canRecord(keyCode: event.keyCode, modifiers: held) {
                    current.keyBinding = HotkeyBinding(keyCode: event.keyCode, modifiers: held)
                    message = nil
                } else {
                    message = "Add a modifier or press a function key."
                }
            }
        case .keyUp:
            if let binding = current.keyBinding, binding.keyCode == event.keyCode {
                save(binding, for: current.slot)
                stopRecording()
                return nil
            }
        default: break
        }
        recording = current
        return nil
    }
}
