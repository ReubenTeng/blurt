import AppKit
import BlurtCore
import SwiftUI

@MainActor
final class MeetingsWindow {
    private let controller: MeetingController
    private let settings: SettingsStore
    private var window: NSWindow?

    init(controller: MeetingController, settings: SettingsStore) {
        self.controller = controller
        self.settings = settings
    }

    func open(_ id: UUID? = nil) {
        if let id { controller.selection = id }
        if window == nil {
            let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 1080, height: 690),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = "Meetings"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: MeetingsView(controller: controller, settings: settings))
            window.contentMinSize = .init(width: 900, height: 520)
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func start(_ app: MeetingController.Detection? = nil) {
        open()
        Task {
            await controller.requestStart(app: app, settings: settings.preferences.settings,
                                          vocabulary: settings.preferences.dictionary.map(\.written))
        }
    }
}

@MainActor
struct MeetingsView: View {
    @ObservedObject var controller: MeetingController
    @ObservedObject var settings: SettingsStore
    @State private var search = ""
    @State private var deleteID: UUID?

    var body: some View {
        HSplitView {
            sidebar.frame(minWidth: 195, idealWidth: 225, maxWidth: 300)
            VStack(spacing: 0) {
                if let error = controller.error {
                    HStack {
                        Label(error, systemImage: "exclamationmark.triangle")
                        Spacer()
                        Button("Dismiss") { controller.error = nil }
                    }.padding(10).background(.orange.opacity(0.12))
                }
                if let meeting = controller.selected {
                    MeetingDetail(controller: controller, meeting: meeting).id(meeting.id)
                } else {
                    ContentUnavailableView("No meeting selected", systemImage: "text.bubble")
                }
            }.frame(minWidth: 690, maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(isPresented: $controller.permissionSheet) {
            VStack(alignment: .leading, spacing: 16) {
                Label("Record call audio", systemImage: "speaker.wave.2").font(.title2.weight(.semibold))
                Text("Allow Blurt to capture system audio so it can transcribe other speakers. Audio stays on this Mac.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Use microphone only") { resolve(false) }
                    Spacer()
                    Button("Request access") { resolve(true) }.keyboardShortcut(.defaultAction)
                }
            }.padding(24).frame(width: 440).interactiveDismissDisabled()
        }
        .alert("Delete this meeting?", isPresented: Binding(get: { deleteID != nil }, set: { if !$0 { deleteID = nil } })) {
            Button("Delete", role: .destructive) { if let deleteID { controller.delete(deleteID) }; deleteID = nil }
            Button("Cancel", role: .cancel) { deleteID = nil }
        } message: {
            Text("This deletes the notes, transcript, and saved audio.")
        }
    }

    private var sidebar: some View {
        let days = Dictionary(grouping: MeetingStore.search(search, in: controller.meetings)) {
            Calendar.current.startOfDay(for: $0.startedAt)
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Meetings").font(.title2.weight(.semibold))
                Spacer()
                Button { Task {
                    await controller.requestStart(settings: settings.preferences.settings,
                                                  vocabulary: settings.preferences.dictionary.map(\.written))
                } } label: { Image(systemName: "plus") }
                    .help("Start meeting notes").accessibilityLabel("Start meeting notes")
                    .disabled(controller.busy || controller.permissionSheet)
            }.padding([.top, .horizontal], 14)
            TextField("Search meetings", text: $search).textFieldStyle(.roundedBorder).padding(.horizontal, 12)
            List(selection: $controller.selection) {
                ForEach(days.keys.sorted(by: >), id: \.self) { day in
                    Section(day.formatted(date: .abbreviated, time: .omitted)) {
                        ForEach(days[day] ?? []) { meeting in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(meeting.displayTitle).lineLimit(1)
                                Text(meeting.startedAt, style: .time).font(.caption).foregroundStyle(.secondary)
                            }.padding(.vertical, 3).tag(meeting.id)
                                .contextMenu {
                                    Button("Delete…", role: .destructive) { deleteID = meeting.id }
                                        .disabled(controller.activeID == meeting.id)
                                }
                        }
                    }
                }
            }.listStyle(.sidebar)
        }.background(.bar)
    }

    private func resolve(_ request: Bool) {
        Task {
            await controller.resolvePermission(request: request, settings: settings.preferences.settings,
                                               vocabulary: settings.preferences.dictionary.map(\.written))
        }
    }
}

@MainActor
private struct MeetingDetail: View {
    enum Tab: String, CaseIterable { case enhanced = "Enhanced notes", transcript = "Transcript", notes = "My notes" }
    @ObservedObject var controller: MeetingController
    let meeting: Meeting
    @State private var tab = Tab.enhanced
    @FocusState private var notesFocused: Bool
    @State private var speaker: String?
    @State private var name = ""
    @State private var question = ""
    @State private var answer: String?
    @State private var asking = false
    @State private var checked: Set<Int> = []
    @State private var exportError: String?

    private var live: Bool { controller.capturing && controller.activeID == meeting.id }
    private var generating: Bool { controller.phase == .summarising && controller.activeID == meeting.id }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if live {
                HSplitView {
                    editor.frame(minWidth: 220, maxWidth: .infinity)
                    transcript.frame(minWidth: 270, maxWidth: .infinity)
                }
            } else {
                HStack {
                    Picker("View", selection: $tab) {
                        ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 345)
                    Spacer()
                    Menu("Export") {
                        Button("Copy as Markdown") { copy(markdown) }
                        Button("Export Markdown…") { export() }
                        Button("Copy action items") { copy(actionMarkdown) }
                            .disabled(meeting.summary?.actionItems.isEmpty != false)
                    }
                }.padding(14)
                switch tab {
                case .enhanced: enhanced
                case .transcript: transcript
                case .notes: editor
                }
            }
        }
        .alert("Rename speaker", isPresented: Binding(get: { speaker != nil }, set: { if !$0 { speaker = nil } })) {
            TextField("Name", text: $name)
            Button("Save") {
                if let speaker {
                    let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    controller.edit(meeting.id) { $0.speakerNames[speaker] = value.isEmpty ? nil : value }
                }
                speaker = nil
            }
            Button("Cancel", role: .cancel) { speaker = nil }
        }
        .alert("Export failed", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK") { exportError = nil }
        } message: { Text(exportError ?? "") }
        .onChange(of: meeting.summary) { checked.removeAll() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Untitled meeting", text: Binding(get: { meeting.title }, set: { controller.rename(meeting.id, to: $0) }))
                .textFieldStyle(.plain).font(.system(size: 27, weight: .semibold))
                .accessibilityLabel("Meeting title")
            HStack(spacing: 12) {
                Label(meetingTime(live ? controller.elapsed : meeting.transcript.duration), systemImage: "clock")
                    .monospacedDigit().foregroundStyle(.secondary)
                if live {
                    meter(.microphone, label: "Mic")
                    meter(.system, label: "System")
                }
                Spacer()
                Picker("Template", selection: Binding(get: { meeting.template }, set: { value in
                    controller.edit(meeting.id) { $0.template = value }
                })) {
                    ForEach(MeetingTemplate.allCases, id: \.self) { Text($0.label).tag($0) }
                }.labelsHidden().fixedSize().accessibilityLabel("Meeting template").disabled(generating)
                if live {
                    Button(controller.phase == .paused ? "Resume" : "Pause") { Task { await controller.togglePause() } }
                    Button("Stop") { Task { await controller.stop() } }.buttonStyle(.borderedProminent)
                } else {
                    Button(meeting.summary == nil ? "Generate notes" : "Regenerate") {
                        tab = .enhanced
                        Task { await controller.regenerate(meeting.id) }
                    }.disabled(controller.busy)
                }
            }.font(.callout)
            if live && controller.showConsent {
                Label("Let participants know you're taking notes", systemImage: "person.2")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if live, let warning = controller.warning { Text(warning).font(.callout).foregroundStyle(.orange) }
            if generating { ProgressView("Preparing enhanced notes", value: controller.progress) }
        }.padding(18)
    }

    private func meter(_ source: MeetingAudioSource, label: String) -> some View {
        HStack(spacing: 5) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            ProgressView(value: Double(controller.levels[source, default: 0]))
                .progressViewStyle(.linear).frame(width: 38)
                .accessibilityLabel("\(label) level")
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("My notes").font(.headline)
                Spacer()
                Button("Heading", systemImage: "number") { append("## ") }.labelStyle(.iconOnly).help("Add heading")
                Button("Bullet", systemImage: "list.bullet") { append("- ") }.labelStyle(.iconOnly).help("Add bullet")
                Button("Task", systemImage: "checkmark.square") { append("- [ ] ") }.labelStyle(.iconOnly).help("Add task")
            }.buttonStyle(.borderless).padding(14)
            Divider()
            TextEditor(text: Binding(get: { meeting.userNotes }, set: { notes in
                controller.edit(meeting.id) { $0.userNotes = notes }
            }))
            .font(.body).focused($notesFocused).accessibilityLabel("My notes")
            .scrollContentBackground(.hidden).padding(10)
            .task(id: live) { if live { notesFocused = true } }
        }
    }

    private func append(_ prefix: String) {
        controller.edit(meeting.id) {
            if !$0.userNotes.isEmpty && !$0.userNotes.hasSuffix("\n") { $0.userNotes += "\n" }
            $0.userNotes += prefix
        }
        notesFocused = true
    }

    private var transcript: some View {
        MeetingTranscriptView(meeting: meeting, live: live) { label in
            name = meeting.speakerNames[label] ?? ""
            speaker = label
        }
    }

    private var enhanced: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let summary = meeting.summary {
                    if !summary.overview.isEmpty { Text(summary.overview).font(.title3).foregroundStyle(.secondary) }
                    let ownLines = Set(meeting.userNotes.split(separator: "\n").map(String.init))
                    ForEach(Array(summary.enhancedNotes.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                        if !line.isEmpty { markdownLine(line, own: ownLines.contains(line)) }
                    }
                    section("Decisions", values: summary.decisions)
                    if !summary.actionItems.isEmpty {
                        Text("Action items").font(.title3.weight(.semibold))
                        ForEach(Array(summary.actionItems.enumerated()), id: \.offset) { index, item in
                            Toggle(actionText(item), isOn: Binding(get: { checked.contains(index) }, set: { value in
                                if value { checked.insert(index) } else { checked.remove(index) }
                            })).toggleStyle(.checkbox)
                        }
                    }
                    section("Open questions", values: summary.openQuestions)
                }
                if !meeting.transcript.segments.isEmpty {
                    Divider()
                    Text("Ask about this meeting").font(.headline)
                    HStack {
                        TextField("Enter a question", text: $question).textFieldStyle(.roundedBorder).onSubmit(ask)
                        Button("Ask", action: ask).disabled(asking || controller.busy || cleanQuestion.isEmpty)
                    }
                    if asking { ProgressView().controlSize(.small) }
                    if let answer { Text(answer) }
                }
            }.textSelection(.enabled).frame(maxWidth: 700, alignment: .leading).padding(24)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private func markdownLine(_ line: String, own: Bool) -> some View {
        let heading = line.hasPrefix("#")
        let content = heading ? String(line.drop(while: { $0 == "#" || $0 == " " })) :
            (line.hasPrefix("- ") ? "• " + line.dropFirst(2) : line)
        return Text((try? AttributedString(markdown: content, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                    ?? AttributedString(content))
            .font(heading ? .title3.weight(.semibold) : .body)
            .padding(.leading, own ? 10 : 0)
            .overlay(alignment: .leading) { if own { Capsule().fill(.tint).frame(width: 2) } }
    }

    @ViewBuilder
    private func section(_ title: String, values: [String]) -> some View {
        if !values.isEmpty {
            Text(title).font(.title3.weight(.semibold))
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in Text("• \(value)") }
        }
    }

    private var cleanQuestion: String { question.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func ask() {
        let input = cleanQuestion
        guard !asking, !controller.busy, !input.isEmpty else { return }
        asking = true
        answer = nil
        Task {
            defer { asking = false }
            do { answer = try await controller.answer(input, id: meeting.id) }
            catch { answer = error.localizedDescription }
        }
    }

    private func actionText(_ item: ActionItem) -> String {
        let owner = item.owner.map { meeting.speakerNames[$0] ?? $0 }
        return [owner, item.text, item.due.map { "Due \($0)" }].compactMap { $0 }.joined(separator: " · ")
    }

    private var actionMarkdown: String {
        (meeting.summary?.actionItems ?? []).enumerated().map { index, item in
            "- [\(checked.contains(index) ? "x" : " ")] \(actionText(item))"
        }.joined(separator: "\n")
    }

    private var markdown: String {
        var parts = ["# \(meeting.displayTitle)"]
        if let summary = meeting.summary {
            parts += [summary.overview, summary.enhancedNotes]
            if !summary.decisions.isEmpty { parts += ["## Decisions", summary.decisions.map { "- \($0)" }.joined(separator: "\n")] }
            if !actionMarkdown.isEmpty { parts += ["## Action items", actionMarkdown] }
            if !summary.openQuestions.isEmpty { parts += ["## Open questions", summary.openQuestions.map { "- \($0)" }.joined(separator: "\n")] }
        }
        if !meeting.userNotes.isEmpty { parts += ["## My notes", meeting.userNotes] }
        return parts.joined(separator: "\n\n") + "\n"
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = meeting.displayTitle.replacingOccurrences(of: "/", with: "-") + ".md"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try markdown.write(to: url, atomically: true, encoding: .utf8) }
            catch { exportError = error.localizedDescription }
        }
    }
}

@MainActor
private struct MeetingTranscriptView: View {
    let meeting: Meeting
    let live: Bool
    let rename: (String) -> Void
    @State private var following = true
    @State private var userScrolling = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(live ? "Live transcript" : "Transcript").font(.headline)
                Spacer()
            }.padding(14)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(meeting.transcript.segments) { segment in row(segment) }
                        Color.clear.frame(height: 1).id("live-end")
                    }.padding(14)
                }
                .defaultScrollAnchor(live ? .bottom : .top, for: .initialOffset)
                .onScrollPhaseChange { _, phase in
                    userScrolling = phase == .interacting || phase == .decelerating
                }
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 32
                } action: { _, nearEnd in
                    if nearEnd || userScrolling { following = nearEnd }
                }
                .onChange(of: meeting.transcript.segments) {
                    if live && following { proxy.scrollTo("live-end", anchor: .bottom) }
                }
                .overlay(alignment: .bottomTrailing) {
                    if live && !following {
                        Button("Jump to live", systemImage: "arrow.down") {
                            following = true
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                                proxy.scrollTo("live-end", anchor: .bottom)
                            }
                        }.buttonStyle(.borderedProminent).padding(10)
                    }
                }
            }
            .overlay {
                if meeting.transcript.segments.isEmpty {
                    ContentUnavailableView(live ? "Waiting for speech" : "No transcript", systemImage: "waveform")
                }
            }
        }
    }

    private func row(_ segment: TranscriptSegment) -> some View {
        let color: Color = switch segment.speaker {
        case "Me": .teal
        case "Speaker 2": .purple
        default: .blue
        }
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Button(meeting.speakerNames[segment.speaker] ?? segment.speaker) { rename(segment.speaker) }
                    .buttonStyle(.plain).help("Rename speaker").fontWeight(.semibold)
                    .foregroundStyle(color)
                Spacer()
                Text(meetingTime(segment.start)).monospacedDigit().foregroundStyle(.secondary)
            }.font(.caption)
            Text(segment.text).foregroundStyle(segment.isFinal ? .primary : .secondary).textSelection(.enabled)
        }.padding(10).background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
    }
}

func meetingTime(_ time: TimeInterval) -> String {
    let seconds = Int(max(0, time))
    return seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        : String(format: "%02d:%02d", seconds / 60, seconds % 60)
}
