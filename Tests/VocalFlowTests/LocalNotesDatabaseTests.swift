import XCTest
@testable import VocalFlow

final class LocalNotesDatabaseTests: XCTestCase {
    private var url: URL!
    private var db: LocalNotesDatabase!

    override func setUpWithError() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("vocalflow-test-\(UUID().uuidString).sqlite")
        db = try LocalNotesDatabase(url: url)
    }

    override func tearDownWithError() throws {
        db = nil
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: url.path + suffix)
        }
    }

    private func segment(_ noteID: UUID, _ start: Int, _ text: String = "hi") -> TranscriptSegment {
        TranscriptSegment(id: UUID(), noteID: noteID, speaker: .them, text: text, startMs: start, endMs: start + 500)
    }

    func testNotesSurviveReopeningTheDatabase() throws {
        var note = Note.newLocal(title: "Launch sync")
        note.enhancedNotes = "### Launch\n- Friday"
        note.startedAt = Date(timeIntervalSince1970: 1_765_000_000)
        try db.saveNote(note)

        db = try LocalNotesDatabase(url: url)   // simulate an app relaunch
        let reloaded = try db.allNotes()
        XCTAssertEqual(reloaded.count, 1)
        XCTAssertEqual(reloaded.first?.title, "Launch sync")
        XCTAssertEqual(reloaded.first?.enhancedNotes, "### Launch\n- Friday")
        XCTAssertEqual(reloaded.first?.startedAt, note.startedAt)
    }

    func testSavingAgainUpdatesInPlace() throws {
        var note = Note.newLocal(title: "Draft")
        try db.saveNote(note)
        note.title = "Final"
        try db.saveNote(note)
        XCTAssertEqual(try db.allNotes().map(\.title), ["Final"])
    }

    func testDeleteRemovesNoteAndTranscript() throws {
        let note = Note.newLocal()
        try db.saveNote(note)
        try db.insertSegments([segment(note.id, 0)])

        try db.deleteNote(id: note.id)
        XCTAssertTrue(try db.allNotes().isEmpty)
        XCTAssertTrue(try db.segments(noteID: note.id).isEmpty)
    }

    func testSegmentsAreIdempotentAndOrdered() throws {
        let noteID = UUID()
        let late = segment(noteID, 5_000, "second")
        let early = segment(noteID, 1_000, "first")
        try db.insertSegments([late, early])
        try db.insertSegments([late])            // duplicate ignored
        XCTAssertEqual(try db.segments(noteID: noteID).map(\.text), ["first", "second"])
    }

    func testFolderLifecycle() throws {
        var folder = Folder(id: UUID(), name: "Clients", createdAt: Date())
        try db.saveFolder(folder)
        folder.name = "Customers"
        try db.saveFolder(folder)
        XCTAssertEqual(try db.allFolders().map(\.name), ["Customers"])

        try db.deleteFolder(id: folder.id)
        XCTAssertTrue(try db.allFolders().isEmpty)
    }
}
