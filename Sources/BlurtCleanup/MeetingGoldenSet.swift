import BlurtCore
import Foundation

public enum MeetingGoldenSet {
    public struct Fixture: Decodable, Sendable {
        struct Row: Decodable, Sendable {
            let second: Double
            let speaker: String
            let text: String
        }

        public struct ExpectedAction: Decodable, Sendable {
            public let owner: String
            public let phrase: String
        }

        public let id: String
        public let template: MeetingTemplate
        public let minutes: Int
        public let notes: String
        public let facts: [String]
        public let forbidden: [String]
        public let actions: [ExpectedAction]
        public let multiChunk: Bool
        let rows: [Row]

        public var request: MeetingSummaryRequest {
            let segments = rows.map {
                TranscriptSegment(start: $0.second, end: $0.second + 1, source: .system,
                                  speaker: $0.speaker, text: $0.text, isFinal: true)
            }
            return MeetingSummaryRequest(transcript: .init(segments: segments, duration: Double(minutes) * 60),
                                         userNotes: notes, template: template)
        }
    }

    public static func load() throws -> [Fixture] {
        let names = ["standup", "coaching", "sales", "planning", "interview", "warehouse"]
        return try names.map { name in
            guard let url = Bundle.module.url(forResource: name, withExtension: "json") else {
                throw BlurtError.other("Missing meeting fixture \(name).")
            }
            return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        }
    }
}
