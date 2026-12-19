import XCTest
@testable import VocalFlow

/// The Granola-style transcript: runs of one voice become blocks, labels say who it was.
final class TranscriptViewTests: XCTestCase {
    private let noteID = UUID()

    private func line(_ speaker: Speaker, _ text: String, at seconds: Double, name: String? = nil) -> TranscriptSegment {
        TranscriptSegment(id: UUID(), noteID: noteID, speaker: speaker, text: text,
                          startMs: Int(seconds * 1000), endMs: Int(seconds * 1000) + 1500, speakerName: name)
    }

    func testRunsOfOneVoiceBecomeBlocks() {
        let blocks = TranscriptView.blocks(from: [
            line(.me, "Okay.", at: 0),
            line(.them, "समझ गया ना क्या बोल रहा हूँ।", at: 3, name: "Mritunjoy Das"),
            line(.them, "  ", at: 4, name: "Mritunjoy Das"),        // empty: skipped
            line(.me, "Take.", at: 9),
            line(.me, "ठीक है, ओके।", at: 11),
            line(.them, "Bye.", at: 20, name: "Speaker 1"),
            line(.me, "Later.", at: 100),                          // over a minute after "ठीक है": new block
        ])
        XCTAssertEqual(blocks.map(\.lines), [["Okay."], ["समझ गया ना क्या बोल रहा हूँ।"], ["Take.", "ठीक है, ओके।"],
                                             ["Bye."], ["Later."]])
        XCTAssertEqual(blocks.map(\.name), [nil, "Mritunjoy Das", nil, "Speaker 1", nil])
        XCTAssertEqual(blocks[2].startMs, 9000)
    }

    func testLabels() {
        func label(_ speaker: Speaker, _ name: String?, me: String = "SNEHA MISHRA") -> String {
            TranscriptView.style(for: .init(speaker: speaker, name: name, startMs: 0, lines: ["x"]), myName: me).label
        }
        XCTAssertEqual(label(.me, nil), "SNEHA MISHRA's mic")
        XCTAssertEqual(label(.me, nil, me: "  "), "Your mic")
        XCTAssertEqual(label(.them, "Mritunjoy Das"), "Mritunjoy Das")
        XCTAssertEqual(label(.them, "Speaker 2"), "Speaker 2")
        XCTAssertEqual(label(.them, nil), "Other side")
        XCTAssertTrue(TranscriptView.isPersonName("Mritunjoy Das"))
        XCTAssertFalse(TranscriptView.isPersonName("Speaker 12"))
        XCTAssertFalse(TranscriptView.isPersonName(nil))
    }
}
