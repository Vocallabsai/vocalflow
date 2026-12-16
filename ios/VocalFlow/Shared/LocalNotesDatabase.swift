import Foundation
import SQLite3

// ============================================================
// On-Mac storage for every note, transcript line and folder — the source of truth
// the UI reads from. Lives at ~/Library/Application Support/VocalFlow/notes.sqlite.
// ============================================================

struct LocalDatabaseError: LocalizedError {
    let message: String
    var errorDescription: String? { "Local notes database: \(message)" }
}

enum SQLValue {
    case text(String)
    case int(Int)
    case null

    static func optionalText(_ value: String?) -> SQLValue { value.map(SQLValue.text) ?? .null }
}

/// Minimal synchronous SQLite wrapper (one connection, used from the main actor).
final class SQLiteConnection {
    private var handle: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(path: String) throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "could not open \(path)"
            sqlite3_close(handle)
            handle = nil
            throw LocalDatabaseError(message: message)
        }
        try exec("PRAGMA journal_mode = WAL; PRAGMA busy_timeout = 3000;")
    }

    deinit { sqlite3_close(handle) }

    func exec(_ sql: String) throws {
        var errorPointer: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(handle, sql, nil, nil, &errorPointer) == SQLITE_OK else {
            let message = errorPointer.map { String(cString: $0) } ?? "exec failed"
            sqlite3_free(errorPointer)
            throw LocalDatabaseError(message: message)
        }
    }

    /// Run a statement; returns the number of rows changed.
    @discardableResult
    func run(_ sql: String, _ params: [SQLValue] = []) throws -> Int {
        let statement = try prepare(sql, params)
        defer { sqlite3_finalize(statement) }
        let rc = sqlite3_step(statement)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw lastError() }
        return Int(sqlite3_changes(handle))
    }

    func query<T>(_ sql: String, _ params: [SQLValue] = [], _ map: (Row) throws -> T) throws -> [T] {
        let statement = try prepare(sql, params)
        defer { sqlite3_finalize(statement) }
        var rows: [T] = []
        while true {
            let rc = sqlite3_step(statement)
            if rc == SQLITE_ROW {
                rows.append(try map(Row(statement: statement)))
            } else if rc == SQLITE_DONE {
                return rows
            } else {
                throw lastError()
            }
        }
    }

    func transaction(_ body: () throws -> Void) throws {
        try exec("BEGIN IMMEDIATE")
        do {
            try body()
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    struct Row {
        fileprivate let statement: OpaquePointer
        func text(_ column: Int32) -> String? {
            sqlite3_column_text(statement, column).map { String(cString: $0) }
        }
        func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
    }

    private func prepare(_ sql: String, _ params: [SQLValue]) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw lastError()
        }
        for (index, value) in params.enumerated() {
            let position = Int32(index + 1)
            switch value {
            case .text(let string): sqlite3_bind_text(statement, position, string, -1, Self.transient)
            case .int(let number):  sqlite3_bind_int64(statement, position, Int64(number))
            case .null:             sqlite3_bind_null(statement, position)
            }
        }
        return statement
    }

    private func lastError() -> LocalDatabaseError {
        LocalDatabaseError(message: String(cString: sqlite3_errmsg(handle)))
    }
}

final class LocalNotesDatabase {
    private let db: SQLiteConnection
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    /// ~/Library/Application Support/VocalFlow/notes.sqlite
    static func defaultURL() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        let folder = support.appendingPathComponent("VocalFlow", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("notes.sqlite")
    }

    init(url: URL) throws {
        db = try SQLiteConnection(path: url.path)
        // `version` / `dirty` / `deleted` / `synced` are unused leftovers of an earlier
        // build that synced to a server; kept so existing files open unchanged.
        try db.exec("""
        CREATE TABLE IF NOT EXISTS notes (
          id       TEXT PRIMARY KEY,
          json     TEXT NOT NULL,          -- the Note, JSON-encoded
          version  INTEGER NOT NULL DEFAULT 1,
          dirty    INTEGER NOT NULL DEFAULT 1,
          deleted  INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS segments (
          id        TEXT PRIMARY KEY,
          note_id   TEXT NOT NULL,
          speaker   TEXT NOT NULL,
          text      TEXT NOT NULL,
          start_ms  INTEGER NOT NULL,
          end_ms    INTEGER NOT NULL,
          synced    INTEGER NOT NULL DEFAULT 0
        );
        CREATE INDEX IF NOT EXISTS segments_by_note ON segments (note_id, start_ms);
        CREATE TABLE IF NOT EXISTS folders (
          id      TEXT PRIMARY KEY,
          json    TEXT NOT NULL,
          dirty   INTEGER NOT NULL DEFAULT 1,
          deleted INTEGER NOT NULL DEFAULT 0
        );
        -- Rows the sync build had marked for server deletion: they're gone for good now.
        DELETE FROM segments WHERE note_id IN (SELECT id FROM notes WHERE deleted = 1);
        DELETE FROM notes WHERE deleted = 1;
        DELETE FROM folders WHERE deleted = 1;
        """)
        // Who said each line (browser extension / diarization), added later: older files get the column.
        let segmentColumns = try db.query("PRAGMA table_info(segments)") { $0.text(1) ?? "" }
        if !segmentColumns.contains("speaker_name") {
            try db.exec("ALTER TABLE segments ADD COLUMN speaker_name TEXT")
        }
    }

    // MARK: - Notes

    func allNotes() throws -> [Note] {
        try db.query("SELECT json FROM notes WHERE deleted = 0") { try decodeNote($0.text(0)) }
    }

    func saveNote(_ note: Note) throws {
        try db.run("""
        INSERT INTO notes (id, json) VALUES (?, ?)
        ON CONFLICT(id) DO UPDATE SET json = excluded.json
        """, [.text(key(note.id)), .text(try encode(note))])
    }

    /// Delete the note and its transcript.
    func deleteNote(id: UUID) throws {
        try db.transaction {
            try db.run("DELETE FROM segments WHERE note_id = ?", [.text(key(id))])
            try db.run("DELETE FROM notes WHERE id = ?", [.text(key(id))])
        }
    }

    // MARK: - Transcript segments

    func segments(noteID: UUID) throws -> [TranscriptSegment] {
        try db.query("""
        SELECT id, note_id, speaker, text, start_ms, end_ms, speaker_name FROM segments
        WHERE note_id = ? ORDER BY start_ms
        """, [.text(key(noteID))], segment(from:))
    }

    /// Idempotent: lines already stored are ignored.
    func insertSegments(_ segments: [TranscriptSegment]) throws {
        try db.transaction {
            for s in segments {
                try db.run("""
                INSERT OR IGNORE INTO segments (id, note_id, speaker, text, start_ms, end_ms, speaker_name)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """, [.text(key(s.id)), .text(key(s.noteID)), .text(s.speaker.rawValue), .text(s.text),
                      .int(s.startMs), .int(s.endMs), .optionalText(s.speakerName)])
            }
        }
    }

    /// Changes who said stored lines (names from Google Meet arrive after a line is saved).
    func updateSpeakerNames(_ names: [UUID: String?]) throws {
        try db.transaction {
            for (id, name) in names {
                _ = try db.run("UPDATE segments SET speaker_name = ? WHERE id = ?", [.optionalText(name), .text(key(id))])
            }
        }
    }

    // MARK: - Folders

    func allFolders() throws -> [Folder] {
        try db.query("SELECT json FROM folders WHERE deleted = 0") { try decodeFolder($0.text(0)) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    func saveFolder(_ folder: Folder) throws {
        try db.run("""
        INSERT INTO folders (id, json) VALUES (?, ?)
        ON CONFLICT(id) DO UPDATE SET json = excluded.json
        """, [.text(key(folder.id)), .text(try encode(folder))])
    }

    func deleteFolder(id: UUID) throws {
        try db.run("DELETE FROM folders WHERE id = ?", [.text(key(id))])
    }

    // MARK: - Helpers

    /// UUIDs are stored lowercased so lookups never depend on string case.
    private func key(_ id: UUID) -> String { id.uuidString.lowercased() }

    private func encode<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decodeNote(_ json: String?) throws -> Note {
        try decoder.decode(Note.self, from: Data((json ?? "").utf8))
    }

    private func decodeFolder(_ json: String?) throws -> Folder {
        try decoder.decode(Folder.self, from: Data((json ?? "").utf8))
    }

    private func segment(from row: SQLiteConnection.Row) throws -> TranscriptSegment {
        guard let id = UUID(uuidString: row.text(0) ?? ""),
              let noteID = UUID(uuidString: row.text(1) ?? ""),
              let speaker = Speaker(rawValue: row.text(2) ?? "") else {
            throw LocalDatabaseError(message: "corrupt transcript row")
        }
        return TranscriptSegment(id: id, noteID: noteID, speaker: speaker, text: row.text(3) ?? "",
                                 startMs: row.int(4), endMs: row.int(5), speakerName: row.text(6))
    }
}
