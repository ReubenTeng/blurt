import BlurtCore
import Foundation

@MainActor
struct MeetingStore {
    var root = BlurtPaths.meetings

    func folder(_ id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func list() throws -> [Meeting] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        let folders = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        return folders.compactMap { folder in
            guard let id = UUID(uuidString: folder.lastPathComponent),
                  let data = try? Data(contentsOf: folder.appendingPathComponent("meeting.json")),
                  let meeting = try? JSONDecoder().decode(Meeting.self, from: data),
                  meeting.id == id else { return nil }
            return meeting
        }.sorted { $0.startedAt > $1.startedAt }
    }

    func save(_ meeting: Meeting) throws {
        let directory = folder(meeting.id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(meeting).write(to: directory.appendingPathComponent("meeting.json"), options: .atomic)
    }

    func delete(_ id: UUID) throws {
        let url = folder(id)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    static func search(_ query: String, in meetings: [Meeting]) -> [Meeting] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return meetings.filter { meeting in
            query.isEmpty || meeting.displayTitle.localizedStandardContains(query)
                || meeting.userNotes.localizedStandardContains(query)
                || meeting.transcript.segments.contains { $0.text.localizedStandardContains(query) }
        }
    }
}

extension Meeting {
    var displayTitle: String { title.isEmpty ? "Untitled meeting" : title }
}

extension MeetingTemplate {
    var label: String {
        switch self {
        case .general: "General"
        case .oneOnOne: "One-on-one"
        case .standup: "Stand-up"
        case .interview: "Interview"
        case .salesCall: "Sales call"
        case .lecture: "Lecture"
        }
    }
}
