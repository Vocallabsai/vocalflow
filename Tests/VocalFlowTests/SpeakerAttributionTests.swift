import XCTest
@testable import VocalFlow

final class DiarizationTests: XCTestCase {
    private func words(_ speakers: [Int?]) -> [LiveMessage.Word] {
        speakers.map { s in
            try! JSONDecoder().decode(LiveMessage.Word.self, from: Data((s.map { #"{"speaker":\#($0)}"# } ?? "{}").utf8))
        }
    }

    func testMostWordsWin() {
        XCTAssertEqual(MeetingTranscriber.mainSpeaker(words([1, 1, 0, 1])), 1)
        XCTAssertEqual(MeetingTranscriber.mainSpeaker(words([2, 3])), 2, "a tie goes to the lower number")
        XCTAssertNil(MeetingTranscriber.mainSpeaker(words([nil, nil])))
        XCTAssertNil(MeetingTranscriber.mainSpeaker([]))
    }
}

final class NamedTurnsTests: XCTestCase {
    private let noteID = UUID()

    private func line(_ text: String, _ start: Int, _ name: String?) -> TranscriptSegment {
        TranscriptSegment(id: UUID(), noteID: noteID, speaker: .them, text: text,
                          startMs: start, endMs: start + 800, speakerName: name)
    }

    func testDifferentPeopleOnTheOtherSideAreSeparateTurns() {
        let turns = NoteEnhancer.turns(from: [
            line("Hi all.", 0, "Priya"), line("Let's start.", 1_000, "Priya"),
            line("Sounds good.", 2_000, "Arjun"), line("Agreed.", 3_000, nil),
        ])
        XCTAssertEqual(turns.map(\.label), ["Priya", "Arjun", "Them"])
        XCTAssertEqual(turns.first?.text, "Hi all. Let's start.")
    }

    func testNamesAreStoredWithTheTranscript() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("panda-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let db = try LocalNotesDatabase(url: url)
        try db.insertSegments([line("Hello.", 0, "Priya"), line("Hey.", 1_000, nil)])
        let stored = try db.segments(noteID: noteID)
        XCTAssertEqual(stored.map(\.speakerName), ["Priya", nil])
        XCTAssertEqual(stored.map(\.label), ["Priya", "Them"])
        // Opening it again (the migration runs once) keeps the names.
        XCTAssertEqual(try LocalNotesDatabase(url: url).segments(noteID: noteID).first?.speakerName, "Priya")
    }
}
