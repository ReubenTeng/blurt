import BlurtCore
import Foundation
import SQLite3

@MainActor
final class SettingsStore: ObservableObject {
    struct Preferences: Codable {
        var settings = BlurtSettings()
        var dictionary: [DictionaryEntry] = []
        var snippets: [Snippet] = []
        var onboarded = false
        var fnWarningDismissed: Bool?
    }

    private let defaults: UserDefaults
    @Published var preferences: Preferences {
        didSet {
            if let data = try? JSONEncoder().encode(preferences) {
                defaults.set(data, forKey: "BlurtPreferences")
            }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        preferences = defaults.data(forKey: "BlurtPreferences").flatMap {
            try? JSONDecoder().decode(Preferences.self, from: $0)
        } ?? Preferences()
    }
}

@MainActor
final class HistoryStore: ObservableObject {
    @Published private(set) var items: [HistoryItem] = []
    @Published private(set) var error: String?
    private let url: URL

    init(url: URL = BlurtPaths.historyDatabase) {
        self.url = url
        update { db in
            try execute(db, "CREATE TABLE IF NOT EXISTS history (id TEXT PRIMARY KEY, date REAL, item BLOB NOT NULL)")
        }
    }

    func add(_ item: HistoryItem) {
        update { db in
            let data = try JSONEncoder().encode(item)
            try statement(db, "INSERT INTO history VALUES (?, ?, ?)") { stmt in
                try bindID(item.id, to: stmt, db: db)
                try check(sqlite3_bind_double(stmt, 2, item.date.timeIntervalSince1970), db)
                try data.withUnsafeBytes {
                    try check(sqlite3_bind_blob(stmt, 3, $0.baseAddress, Int32($0.count), transient), db)
                }
                try check(sqlite3_step(stmt), db, expected: SQLITE_DONE)
            }
        }
    }

    func delete(_ id: UUID) {
        update { db in
            try statement(db, "DELETE FROM history WHERE id = ?") { stmt in
                try bindID(id, to: stmt, db: db)
                try check(sqlite3_step(stmt), db, expected: SQLITE_DONE)
            }
        }
    }

    func clear() { update { try execute($0, "DELETE FROM history") } }

    func percentile(_ fraction: Double) -> Double {
        let values = items.map(\.totalLatencySeconds).sorted()
        guard !values.isEmpty else { return 0 }
        return values[max(0, Int(ceil(Double(values.count) * fraction)) - 1)]
    }

    // Estimate time saved against a baseline of 40 typed words per minute.
    var wordsPerMinuteSaved: Double {
        let words = items.reduce(0) { $0 + $1.finalText.split(whereSeparator: \.isWhitespace).count }
        let seconds = items.reduce(0.0) { $0 + $1.audioSeconds + $1.totalLatencySeconds }
        return seconds > 0 ? max(0, Double(words) * 60 / seconds - 40) : 0
    }

    private var transient: sqlite3_destructor_type { unsafeBitCast(-1, to: sqlite3_destructor_type.self) }

    private func bindID(_ id: UUID, to stmt: OpaquePointer, db: OpaquePointer) throws {
        try check(sqlite3_bind_text(stmt, 1, id.uuidString, -1, transient), db)
    }

    private func update(_ operation: (OpaquePointer) throws -> Void) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var handle: OpaquePointer?
            defer { sqlite3_close(handle) }
            let status = sqlite3_open(url.path, &handle)
            guard let db = handle else { throw BlurtError.other("Could not open history.") }
            try check(status, db)
            sqlite3_busy_timeout(db, 1000)
            try operation(db)
            var loaded: [HistoryItem] = []
            try statement(db, "SELECT item FROM history ORDER BY date DESC, rowid DESC") { stmt in
                var status = sqlite3_step(stmt)
                while status == SQLITE_ROW {
                    if let blob = sqlite3_column_blob(stmt, 0) {
                        let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(stmt, 0)))
                        loaded.append(try JSONDecoder().decode(HistoryItem.self, from: data))
                    }
                    status = sqlite3_step(stmt)
                }
                try check(status, db, expected: SQLITE_DONE)
            }
            items = loaded
            error = nil
        } catch {
            self.error = "History: \(error)"
        }
    }

    private func execute(_ db: OpaquePointer, _ sql: String) throws {
        try check(sqlite3_exec(db, sql, nil, nil, nil), db)
    }

    private func statement(_ db: OpaquePointer, _ sql: String, _ body: (OpaquePointer) throws -> Void) throws {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        try check(sqlite3_prepare_v2(db, sql, -1, &stmt, nil), db)
        guard let stmt else { throw BlurtError.other("Could not prepare history statement.") }
        try body(stmt)
    }

    private func check(_ status: Int32, _ db: OpaquePointer, expected: Int32 = SQLITE_OK) throws {
        guard status == expected else { throw BlurtError.other(String(cString: sqlite3_errmsg(db))) }
    }
}
