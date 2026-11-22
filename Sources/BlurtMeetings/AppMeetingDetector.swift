import os
import BlurtCore
import CoreGraphics
import Foundation

package struct MeetingDebounce {
    package init() {}
    private var streaks: [String: Int] = [:]
    private var active: Set<String> = []

    package mutating func update(_ inputs: [String: String]) -> [MeetingDetectionEvent] {
        var events: [MeetingDetectionEvent] = []
        for id in Set(streaks.keys).union(inputs.keys).sorted() {
            if let name = inputs[id] {
                streaks[id] = min(2, max(0, streaks[id] ?? 0) + 1)
                if streaks[id] == 2, active.insert(id).inserted {
                    events.append(.started(appName: name, bundleID: id))
                }
            } else if active.contains(id), (streaks[id] ?? 0) > -2 {
                streaks[id] = min(0, streaks[id] ?? 0) - 1
            } else {
                streaks[id] = nil
                if active.remove(id) != nil { events.append(.ended(bundleID: id)) }
            }
        }
        return events
    }
}

public final class AppMeetingDetector: MeetingDetector {
    private struct Run {
        var task: Task<Void, Never>
        var events: AsyncStream<MeetingDetectionEvent>.Continuation
    }
    private let run = OSAllocatedUnfairLock<Run?>(initialState: nil)
    private let source: @Sendable () -> [String: String]

    public convenience init() { self.init(source: Self.activeApps) }
    package init(source: @escaping @Sendable () -> [String: String]) { self.source = source }

    public func start() -> AsyncStream<MeetingDetectionEvent> {
        let (stream, events) = AsyncStream.makeStream(of: MeetingDetectionEvent.self, bufferingPolicy: .bufferingNewest(64))
        run.withLock { run in
            run?.task.cancel()
            run?.events.finish()
            let task = Task.detached { [source] in
                var debounce = MeetingDebounce()
                while !Task.isCancelled {
                    for event in debounce.update(source()) { events.yield(event) }
                    do { try await Task.sleep(for: .seconds(1)) } catch { break }
                }
                events.finish()
            }
            run = Run(task: task, events: events)
        }
        return stream
    }

    public func stop() {
        run.withLock {
            $0?.task.cancel()
            $0?.events.finish()
            $0 = nil
        }
    }

    deinit { stop() }

    private static func activeApps() -> [String: String] {
        let known = [
            ("us.zoom.xos", "Zoom"), ("com.microsoft.teams2", "Microsoft Teams"),
            ("com.microsoft.teams", "Microsoft Teams"), ("com.cisco.webexmeetingsapp", "Webex"),
            ("com.cisco.webex2", "Webex"), ("com.webex.meetingmanager", "Webex"),
            ("com.apple.FaceTime", "FaceTime"), ("com.tinyspeck.slackmacgap", "Slack"),
        ]
        let browsers = [
            ("com.apple.Safari", "Safari"), ("com.google.Chrome", "Google Chrome"),
            ("com.microsoft.edgemac", "Microsoft Edge"), ("org.mozilla.firefox", "Firefox"),
            ("com.brave.Browser", "Brave"),
        ]
        let processes = AudioProcess.current()
        var results: [String: String] = [:]
        for process in processes where process.usesInput {
            if let (id, name) = known.first(where: { process.matches($0.0) }) {
                results[id] = name
            } else if let (id, name) = browsers.first(where: { process.matches($0.0) }),
                      results[id] == nil {
                let candidates = Set(processes.filter { $0.matches(id) }.map(\.pid))
                if browserMayBeInMeeting(windowOwners: candidates) { results[id] = name }
            }
        }
        return results
    }

    private static func browserMayBeInMeeting(windowOwners: Set<pid_t>) -> Bool {
        guard CGPreflightScreenCaptureAccess(),
              let windows = CGWindowListCopyWindowInfo(.excludeDesktopElements, kCGNullWindowID) as? [[String: Any]]
        else { return true }
        let titles = windows.compactMap { window -> String? in
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, windowOwners.contains(pid),
                  let title = window[kCGWindowName as String] as? String, !title.isEmpty else { return nil }
            return title.lowercased()
        }
        return titles.isEmpty || titles.contains { title in
            title.hasPrefix("meet") || title.contains("teams") || title.contains("meet.google.com")
        }
    }
}
