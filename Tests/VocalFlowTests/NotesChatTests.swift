import XCTest
@testable import VocalFlow

final class NotesChatTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_765_400_000)

    private func note(_ title: String, daysAgo: Double, enhanced: String? = nil, mine: String = "") -> Note {
        var n = Note.newLocal(title: title)
        n.startedAt = now.addingTimeInterval(-daysAgo * 86_400)
        n.enhancedNotes = enhanced
        n.userNotes = mine
        return n
    }

    func testNewestNotesFirstAndEmptyNotesSkipped() {
        let blocks = NotesChat.contextBlocks(from: [
            note("Old sync", daysAgo: 5, enhanced: "- old"),
            note("Empty", daysAgo: 0),
            note("Today sync", daysAgo: 0.1, mine: "typed by me"),
        ], since: nil)
        XCTAssertEqual(blocks.count, 2)
        XCTAssertTrue(blocks[0].hasPrefix("### Today sync"))
        XCTAssertTrue(blocks[0].hasSuffix("typed by me"))
        XCTAssertTrue(blocks[1].hasPrefix("### Old sync"))
    }

    func testEnhancedNotesPreferredOverTypedNotes() {
        let block = NotesChat.noteBlock(note("Sync", daysAgo: 1, enhanced: "AI version", mine: "raw"))
        XCTAssertEqual(block?.hasSuffix("AI version"), true)
    }

    func testLookbackWindowFiltersOlderNotes() {
        let since = now.addingTimeInterval(-7 * 86_400)
        let blocks = NotesChat.contextBlocks(from: [
            note("This week", daysAgo: 2, enhanced: "a"),
            note("Last month", daysAgo: 20, enhanced: "b"),
        ], since: since)
        XCTAssertEqual(blocks.count, 1)
        XCTAssertTrue(blocks[0].contains("This week"))
    }

    func testBudgetIsRespected() {
        let long = String(repeating: "x", count: 3_000)
        let notes = (0..<20).map { note("N\($0)", daysAgo: Double($0), enhanced: long) }
        let blocks = NotesChat.contextBlocks(from: notes, since: nil, budget: 10_000)
        let total = blocks.reduce(0) { $0 + $1.count }
        XCTAssertLessThanOrEqual(total, 10_000 + 20)   // + truncation marker
        XCTAssertTrue(blocks[0].contains("N0"), "newest kept first")
        XCTAssertTrue(blocks.last?.hasSuffix("[…truncated]") ?? false)
    }

    func testMessagesIncludeContextHistoryAndQuestion() {
        let history = [
            ChatMessage(role: .user, text: "first question"),
            ChatMessage(role: .assistant, text: "oops", isError: true),
            ChatMessage(role: .assistant, text: "first answer"),
        ]
        let messages = NotesChat.buildMessages(question: "What about pricing?",
                                               notes: [note("Pricing review", daysAgo: 1, enhanced: "- $10/month")],
                                               history: history, now: now, since: nil)
        XCTAssertEqual(messages.first?["role"], "system")
        XCTAssertTrue(messages.first?["content"]?.contains("- $10/month") ?? false)
        XCTAssertEqual(messages.map { $0["role"] ?? "" }, ["system", "user", "assistant", "user"],
                       "error messages are not sent back to the model")
        XCTAssertEqual(messages.last?["content"], "What about pricing?")
    }

    func testNoNotesSaysSoInsteadOfInventing() {
        let messages = NotesChat.buildMessages(question: "Anything?", notes: [], history: [], now: now, since: nil)
        XCTAssertTrue(messages[0]["content"]?.contains("(no meeting notes in this period)") ?? false)
    }

    func testRecipesHaveSensibleWindows() {
        XCTAssertEqual(NotesChatRecipe.weeklyRecap.lookbackDays, 7)
        XCTAssertEqual(NotesChatRecipe.recentTodos.lookbackDays, 14)
        XCTAssertEqual(NotesChatRecipe.keyDecisions.lookbackDays, 30)
    }
}
