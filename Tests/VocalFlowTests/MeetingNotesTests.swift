import XCTest
@testable import VocalFlow

final class NoteEnhancerTests: XCTestCase {
    private let noteID = UUID()

    private func seg(_ speaker: Speaker, _ text: String, _ start: Int, _ end: Int) -> TranscriptSegment {
        TranscriptSegment(id: UUID(), noteID: noteID, speaker: speaker, text: text, startMs: start, endMs: end)
    }

    func testConsecutiveSameSpeakerSegmentsMergeIntoOneTurn() {
        let turns = NoteEnhancer.turns(from: [
            seg(.them, "Hi team.", 0, 900),
            seg(.them, "Quick update.", 1_200, 2_000),
            seg(.me, "Go ahead.", 2_100, 2_600),
        ])
        XCTAssertEqual(turns.count, 2)
        XCTAssertEqual(turns[0], .init(speaker: .them, startMs: 0, text: "Hi team. Quick update."))
        XCTAssertEqual(turns[1].speaker, .me)
    }

    func testLongPauseStartsANewTurnForSameSpeaker() {
        let turns = NoteEnhancer.turns(from: [
            seg(.me, "First.", 0, 1_000),
            seg(.me, "Much later.", 10_000, 11_000),
        ])
        XCTAssertEqual(turns.count, 2)
    }

    func testOutOfOrderSegmentsAreSortedAndBlankOnesDropped() {
        let turns = NoteEnhancer.turns(from: [
            seg(.me, "second", 5_000, 6_000),
            seg(.them, "   ", 1_000, 2_000),
            seg(.them, "first", 0, 1_000),
        ])
        XCTAssertEqual(turns.map(\.text), ["first", "second"])
    }

    func testTranscriptTextFormatsTimestampsAndSpeakers() {
        let text = NoteEnhancer.transcriptText([
            seg(.them, "Launch is Friday.", 65_000, 67_000),
            seg(.me, "Great.", 3_725_000, 3_726_000),
        ])
        XCTAssertEqual(text, "[01:05] Them: Launch is Friday.\n[1:02:05] Me: Great.")
    }

    func testVeryLongTranscriptKeepsBeginningAndEnd() {
        let long = String(repeating: "word ", count: 30_000)
        let text = NoteEnhancer.transcriptText([seg(.them, "START " + long + " END", 0, 1_000)])
        XCTAssertLessThan(text.count, NoteEnhancer.maxTranscriptCharacters + 100)
        XCTAssertTrue(text.contains("START"))
        XCTAssertTrue(text.hasSuffix("END"))
        XCTAssertTrue(text.contains("omitted"))
    }

    func testParseExtractsTitleLine() {
        let result = NoteEnhancer.parse("TITLE: Beta launch sync\nTeam agreed on Friday.\n\n### Launch\n- Friday")
        XCTAssertEqual(result.title, "Beta launch sync")
        XCTAssertEqual(result.markdown, "Team agreed on Friday.\n\n### Launch\n- Friday")
    }

    func testParseToleratesMarkdownWrappedTitle() {
        XCTAssertEqual(NoteEnhancer.parse("**TITLE:** Pricing review\nBody").title, "Pricing review")
        XCTAssertEqual(NoteEnhancer.parse("# Title: Pricing review\nBody").title, "Pricing review")
    }

    func testParseWithoutTitleKeepsEverything() {
        let result = NoteEnhancer.parse("### Topic\n- point")
        XCTAssertNil(result.title)
        XCTAssertEqual(result.markdown, "### Topic\n- point")
    }

    func testPromptIncludesNotesTranscriptAndSkipsDefaultTitle() {
        let messages = NoteEnhancer.buildMessages(title: Note.untitled, userNotes: "pricing?",
                                                  segments: [seg(.them, "Price is 10 dollars.", 0, 1_000)])
        XCTAssertEqual(messages.count, 2)
        let user = messages[1]["content"] ?? ""
        XCTAssertFalse(user.contains("Meeting title"))
        XCTAssertTrue(user.contains("My notes:\npricing?"))
        XCTAssertTrue(user.contains("[00:00] Them: Price is 10 dollars."))
    }
}

final class MarkdownBlockTests: XCTestCase {
    func testParsesEnhancerOutputShapes() {
        let blocks = MarkdownBlock.parse("""
        Summary line.

        ### Launch
        - Beta ships **Friday**
          - pricing deck pending
        1. First step
        - [ ] Rahul: send deck
        - [x] Book room
        """)
        XCTAssertEqual(blocks, [
            .paragraph("Summary line."),
            .spacer,
            .heading(level: 3, text: "Launch"),
            .bullet(indent: 0, text: "Beta ships **Friday**"),
            .bullet(indent: 1, text: "pricing deck pending"),
            .numbered(indent: 0, number: "1", text: "First step"),
            .task(indent: 0, done: false, text: "Rahul: send deck"),
            .task(indent: 0, done: true, text: "Book room"),
        ])
    }

    func testCollapsesRepeatedBlankLinesAndTrimsEdges() {
        XCTAssertEqual(MarkdownBlock.parse("\n\nA\n\n\n\nB\n\n"), [.paragraph("A"), .spacer, .paragraph("B")])
    }

    func testHashWithoutTextIsAParagraph() {
        XCTAssertEqual(MarkdownBlock.parse("#"), [.paragraph("#")])
    }
}
