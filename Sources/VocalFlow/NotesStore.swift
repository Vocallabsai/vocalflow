import Foundation
import os.log

private let storeLogger = Logger(subsystem: "com.vocalflow.app", category: "notes")

/// The single source of truth for notes + folders in the UI. Notes are stored only
/// on this Mac (`LocalNotesDatabase`, SQLite in Application Support) — there is no
/// account or server sync.
@MainActor
final class NotesStore: ObservableObject {
    @Published private(set) var notes: [Note] = []
    @Published private(set) var folders: [Folder] = []
    @Published private(set) var isLoading = false
    @Published private(set) var hasLoadedOnce = false
    /// Problems the user should know about (e.g. the database couldn't be opened).
    @Published var lastError: String?

    /// Called after a note is saved / after notes are deleted (the account sync listens).
    var onNoteSaved: ((Note) -> Void)?
    var onNotesDeleted: (([UUID]) -> Void)?

    /// nil only if the database file couldn't be opened — the store then keeps
    /// notes in memory and says so.
    private let database: LocalNotesDatabase?

    init() {
        do {
            database = try LocalNotesDatabase(url: LocalNotesDatabase.defaultURL())
        } catch {
            storeLogger.error("Couldn't open local notes database: \(error.localizedDescription, privacy: .public)")
            database = nil
            lastError = "Couldn't open the notes database on this Mac — notes will only last until AgentPanda quits."
        }
    }

    /// A store on another database file (tests and previews), never the user's notes.
    init(databaseURL: URL) {
        database = try? LocalNotesDatabase(url: databaseURL)
    }

    func note(id: UUID) -> Note? { notes.first { $0.id == id } }

    // MARK: - Loading

    func refresh() async {
        isLoading = true
        defer { isLoading = false; hasLoadedOnce = true }
        guard let database else { return }
        do {
            notes = try database.allNotes().sorted { $0.listDate > $1.listDate }
            folders = try database.allFolders()
            storeLogger.info("Loaded \(self.notes.count) notes, \(self.folders.count) folders from this Mac")
        } catch {
            report(error, context: "read notes from this Mac")
        }
    }

    // MARK: - Notes

    /// The workspace new notes are filed in (the open one); nil before workspaces load.
    var workspaceForNewNotes: () -> UUID? = { WorkspaceStore.shared.workspaceForNewNotes }

    func createNote(title: String = Note.untitled, folderID: UUID? = nil) async -> Note {
        var note = Note.newLocal(title: title, folderID: folderID)
        note.workspaceID = workspaceForNewNotes()
        insertOrReplace(note)
        persist(note)
        return note
    }

    /// Apply an edit (saved to this Mac right away).
    func scheduleSave(_ note: Note) {
        var edited = note
        edited.updatedAt = Date()
        insertOrReplace(edited)
        persist(edited)
        onNoteSaved?(edited)
    }

    /// Same as `scheduleSave`; kept for call sites that mark state transitions.
    func saveNow(_ note: Note) async {
        scheduleSave(note)
    }

    func deleteNote(id: UUID) async {
        notes.removeAll { $0.id == id }
        onNotesDeleted?([id])
        do {
            try database?.deleteNote(id: id)
        } catch {
            report(error, context: "delete the note")
        }
    }

    private func persist(_ note: Note) {
        do {
            try database?.saveNote(note)
        } catch {
            report(error, context: "save the note on this Mac")
        }
    }

    // MARK: - Transcript segments

    func fetchSegments(noteID: UUID) async -> [TranscriptSegment] {
        (try? database?.segments(noteID: noteID)) ?? []
    }

    /// Store finalized transcript lines. Returns false only if the write failed, so
    /// the caller keeps them and retries.
    func insertSegments(_ segments: [TranscriptSegment]) async -> Bool {
        guard !segments.isEmpty, let database else { return true }
        do {
            try database.insertSegments(segments)
            return true
        } catch {
            report(error, context: "save the transcript on this Mac")
            return false
        }
    }

    /// Renames the speaker of lines already stored. Returns false only if the write failed.
    func updateSpeakerNames(_ names: [UUID: String?]) async -> Bool {
        guard !names.isEmpty, let database else { return true }
        do {
            try database.updateSpeakerNames(names)
            return true
        } catch {
            report(error, context: "save speaker names on this Mac")
            return false
        }
    }

    // MARK: - Folders

    func createFolder(name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let folder = Folder(id: UUID(), name: trimmed, createdAt: Date())
        folders.append(folder)
        do {
            try database?.saveFolder(folder)
        } catch {
            report(error, context: "save the folder")
        }
    }

    func deleteFolder(id: UUID) async {
        folders.removeAll { $0.id == id }
        // Notes in the folder move back to Home.
        for note in notes where note.folderID == id {
            var moved = note
            moved.folderID = nil
            insertOrReplace(moved)
            try? database?.saveNote(moved)
        }
        do {
            try database?.deleteFolder(id: id)
        } catch {
            report(error, context: "delete the folder")
        }
    }

    // MARK: - Export / delete everything

    /// Write every note (AI notes, your notes, transcript) as a Markdown file into
    /// `folder`. Returns how many files were written.
    func exportMarkdown(to folder: URL) async throws -> Int {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let dayFormatter = DateFormatter()
        dayFormatter.dateFormat = "yyyy-MM-dd HHmm"
        var used = Set<String>()
        var written = 0
        for note in notes.sorted(by: { $0.listDate < $1.listDate }) {
            let segments = await fetchSegments(noteID: note.id)
            let stem = Self.safeFileName("\(dayFormatter.string(from: note.listDate)) \(note.displayTitle)")
            var base = stem
            var suffix = 2
            while used.contains(base) { base = "\(stem) \(suffix)"; suffix += 1 }
            used.insert(base)
            let text = Self.markdown(for: note, segments: segments)
            try text.write(to: folder.appendingPathComponent(base + ".md"), atomically: true, encoding: .utf8)
            written += 1
        }
        return written
    }

    static func markdown(for note: Note, segments: [TranscriptSegment]) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .full
        formatter.timeStyle = .short
        var parts = ["# \(note.displayTitle)", "_\(formatter.string(from: note.listDate))_"]
        if note.hasEnhancedNotes, let enhanced = note.enhancedNotes {
            parts.append("## Notes\n\n" + enhanced)
        }
        let mine = note.userNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !mine.isEmpty { parts.append("## My notes\n\n" + mine) }
        let transcript = NoteEnhancer.turns(from: segments)
            .map { "**\($0.label)** [\(NoteEnhancer.timestamp(ms: $0.startMs))]: \($0.text)" }
            .joined(separator: "\n\n")
        if !transcript.isEmpty { parts.append("## Transcript\n\n" + transcript) }
        return parts.joined(separator: "\n\n") + "\n"
    }

    static func safeFileName(_ name: String) -> String {
        let banned = CharacterSet(charactersIn: "/\\:?%*|\"<>\n\r\t")
        let cleaned = name.components(separatedBy: banned).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(cleaned.prefix(120))
    }

    /// Delete every note, transcript and folder on this Mac.
    func deleteEverything() async {
        onNotesDeleted?(notes.map(\.id))
        for note in notes { try? database?.deleteNote(id: note.id) }
        for folder in folders { try? database?.deleteFolder(id: folder.id) }
        notes = []
        folders = []
    }

    // MARK: - Helpers

    private func insertOrReplace(_ note: Note) {
        if let index = notes.firstIndex(where: { $0.id == note.id }) {
            notes[index] = note
        } else {
            notes.insert(note, at: 0)
        }
    }

    private func report(_ error: Error, context: String) {
        let message = error.localizedDescription
        storeLogger.error("Failed to \(context, privacy: .public): \(message, privacy: .public)")
        lastError = "Couldn't \(context): \(message)"
    }
}
