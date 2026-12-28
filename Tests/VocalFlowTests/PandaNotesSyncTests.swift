import XCTest
@testable import VocalFlow

@MainActor
final class PandaNotesSyncTests: XCTestCase {
    private var defaults: UserDefaults!
    private var account: AccountManager!
    private var notes: [UUID: Note] = [:]
    private var transcripts: [UUID: [TranscriptSegment]] = [:]
    private var enabled = true
    private var profileName = ""

    override func setUp() async throws {
        StubAuthServer.reset()
        defaults = UserDefaults(suiteName: "PandaNotesSyncTests-\(UUID().uuidString)")
        let auth = SubspaceAuthService(endpoint: URL(string: "https://auth.test/v1/graphql")!,
                                       session: StubAuthServer.session())
        account = AccountManager(auth: auth, storage: InMemoryKeychain())
        account.completeSignIn(AuthSession(authToken: "tok-A", refreshToken: "rt", userId: "user-A",
                                           phone: "+919876543210", tokenExpiry: Date().addingTimeInterval(3600)))
        notes = [:]
        transcripts = [:]
        enabled = true
        profileName = ""
        StubAuthServer.responses["UpsertPandaNote"] = (200, #"{"data":{"insert_karlo_panda_notes_one":{"id":"x"}}}"#)
        StubAuthServer.responses["SoftDeletePandaNote"] = (200, #"{"data":{"update_karlo_panda_notes":{"affected_rows":1}}}"#)
    }

    private func makeSync() -> PandaNotesSync {
        PandaNotesSync(account: account, endpoint: URL(string: "https://db.test/v1/graphql")!,
                      session: StubAuthServer.session(), defaults: defaults, debounce: 0,
                      isEnabled: { [unowned self] in self.enabled }, loadNote: { [unowned self] in self.notes[$0] },
                      loadTranscript: { [unowned self] in self.transcripts[$0] ?? [] },
                      myName: { [unowned self] in self.profileName })
    }

    private func note(ai: String? = "## Decisions\n- **Launch** moves to Friday", title: String = "Weekly sync") -> Note {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let n = Note(id: UUID(), folderID: nil, title: title, userNotes: "my own typing", enhancedNotes: ai,
                     calendarEventID: "cal-1", startedAt: start, endedAt: start.addingTimeInterval(1440),
                     createdAt: start, updatedAt: start)
        notes[n.id] = n
        return n
    }

    private func calls(_ operation: String) -> [StubAuthServer.Call] {
        StubAuthServer.calls.filter { $0.operation == operation }
    }

    func testAINotesAreUpsertedWithTheUsersToken() async throws {
        let sync = makeSync()
        let n = note()
        sync.noteSaved(n)
        await sync.waitForScheduledFlush()

        let call = try XCTUnwrap(calls("UpsertPandaNote").first)
        XCTAssertEqual(call.headers["Authorization"], "Bearer tok-A")
        let object = try XCTUnwrap(call.variables["object"] as? [String: Any])
        XCTAssertEqual(object["id"] as? String, n.id.uuidString.lowercased())
        XCTAssertEqual(object["title"] as? String, "Weekly sync")
        XCTAssertEqual(object["body_md"] as? String, "## Decisions\n- **Launch** moves to Friday")
        XCTAssertEqual(object["body_text"] as? String, "Weekly sync\nDecisions\nLaunch moves to Friday")
        XCTAssertEqual(object["duration_seconds"] as? Int, 1440)
        XCTAssertNotNil(object["meeting_started_at"] as? String)
        XCTAssertTrue(object["transcript"] is NSNull, "no transcript recorded")
        // No user_id (Hasura sets it), no typed notes, no calendar id.
        XCTAssertNil(object["user_id"])
        XCTAssertFalse("\(object)".contains("my own typing"))
        XCTAssertFalse("\(object)".contains("cal-1"))
    }

    func testAnUnchangedSaveSendsNothing() async {
        let sync = makeSync()
        let n = note()
        sync.noteSaved(n)
        await sync.waitForScheduledFlush()
        sync.noteSaved(n)
        await sync.waitForScheduledFlush()
        XCTAssertEqual(calls("UpsertPandaNote").count, 1)

        var edited = n
        edited.enhancedNotes = "## Decisions\n- Launch moves to Monday"
        notes[n.id] = edited
        sync.noteSaved(edited)
        await sync.waitForScheduledFlush()
        XCTAssertEqual(calls("UpsertPandaNote").count, 2)
    }

    private func line(_ note: Note, _ speaker: Speaker, _ text: String, at seconds: Int, name: String? = nil) -> TranscriptSegment {
        TranscriptSegment(id: UUID(), noteID: note.id, speaker: speaker, text: text,
                          startMs: seconds * 1000, endMs: seconds * 1000 + 2000, speakerName: name)
    }

    func testTheTranscriptGoesUpWithTheNotes() async throws {
        let sync = makeSync()
        let n = note()
        transcripts[n.id] = [line(n, .me, "Can we move the launch to Friday?", at: 3),
                             line(n, .them, "Friday works.", at: 65, name: "Riya"),
                             line(n, .them, "Priya will finish the pricing page.", at: 66, name: "Riya")]
        sync.noteSaved(n)
        await sync.waitForScheduledFlush()

        let object = try XCTUnwrap(calls("UpsertPandaNote").first?.variables["object"] as? [String: Any])
        let transcript = try XCTUnwrap(object["transcript"] as? [String: Any])
        XCTAssertEqual(transcript["version"] as? Int, 1)
        XCTAssertEqual(transcript["speakers"] as? [String], ["Me", "Riya"])
        XCTAssertEqual(transcript["participants"] as? [String], [], "not a Google Meet call")
        XCTAssertEqual(transcript["truncated"] as? Bool, false)
        let turns = try XCTUnwrap(transcript["turns"] as? [[String: String]])
        XCTAssertEqual(turns, [["at": "00:03", "speaker": "Me", "text": "Can we move the launch to Friday?"],
                               ["at": "01:05", "speaker": "Riya", "text": "Friday works. Priya will finish the pricing page."]])
    }

    /// In a Google Meet call the extension's names go up: the user's own name instead of "Me",
    /// and everyone Meet listed, the user first.
    func testAMeetCallSendsTheUsersNameAndTheParticipants() async throws {
        let sync = makeSync()
        profileName = "Profile Name"
        var n = note()
        n.selfName = "Sneha Mishra"
        n.participants = ["Riya", "Amit"]
        notes[n.id] = n
        transcripts[n.id] = [line(n, .me, "Shall we start?", at: 1),
                             line(n, .them, "Yes.", at: 4, name: "Riya")]
        sync.noteSaved(n)
        await sync.waitForScheduledFlush()

        let object = try XCTUnwrap(calls("UpsertPandaNote").first?.variables["object"] as? [String: Any])
        let transcript = try XCTUnwrap(object["transcript"] as? [String: Any])
        XCTAssertEqual(transcript["speakers"] as? [String], ["Sneha Mishra", "Riya"])
        XCTAssertEqual(transcript["participants"] as? [String], ["Sneha Mishra", "Riya", "Amit"])
        let turns = try XCTUnwrap(transcript["turns"] as? [[String: String]])
        XCTAssertEqual(turns.map { $0["speaker"] }, ["Sneha Mishra", "Riya"])
    }

    func testAttendanceGoesUpInTheSameUpload() async throws {
        let sync = makeSync()
        var n = note()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        n.attendance = [
            Attendee(name: "Sneha", isMe: true, stays: [.init(start: start, end: start + 1440, ending: .stayed)]),
            Attendee(name: "Riya", isMe: false, stays: [.init(start: start, end: start + 300, ending: .left),
                                                        .init(start: start + 600, end: start + 900, ending: .lastSeen)]),
        ]
        notes[n.id] = n
        sync.noteSaved(n)
        await sync.waitForScheduledFlush()

        XCTAssertEqual(calls("UpsertPandaNote").count, 1)
        let call = try XCTUnwrap(calls("UpsertPandaNote").first)
        let object = try XCTUnwrap(call.variables["object"] as? [String: Any])
        let attendance = try XCTUnwrap(object["attendance"] as? [String: Any])
        XCTAssertEqual(attendance["count"] as? Int, 2)
        let people = try XCTUnwrap(attendance["people"] as? [[String: Any]])
        XCTAssertEqual(people[0]["me"] as? Bool, true)
        XCTAssertEqual(people[1]["name"] as? String, "Riya")
        XCTAssertEqual(people[1]["status"] as? String, "last_seen")
        XCTAssertEqual(people[1]["minutes"] as? Int, 10, "only the time in the call")
        XCTAssertEqual((people[1]["stays"] as? [[String: Any]])?.count, 2)
    }

    /// The column is named only when there's something for it.
    func testNoAttendanceLeavesTheColumnOut() {
        XCTAssertNil(PandaNotesSync.row(for: note(), now: Date())["attendance"])
        XCTAssertNil(PandaNotesSync.attendanceJSON([]))
    }

    func testAHugeCallStillFits() throws {
        let stay = Attendee.Stay(start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 60), ending: .left)
        let crowd = (0..<1500).map { Attendee(name: "Person \($0)", isMe: false, stays: Array(repeating: stay, count: 20)) }
        let json = try XCTUnwrap(PandaNotesSync.attendanceJSON(crowd))
        XCTAssertLessThan(try JSONSerialization.data(withJSONObject: json).count, 700_000)
        XCTAssertEqual(json["count"] as? Int, 1500)
    }

    /// Without Meet, the name from Settings → Profile says who "Me" was.
    func testTheProfileNameStandsInForMeOutsideMeet() throws {
        let n = note()
        let json = try XCTUnwrap(PandaNotesSync.transcriptJSON([line(n, .me, "Hello.", at: 0),
                                                               line(n, .them, "Hi.", at: 9)],
                                                              me: "  Asha  "))
        XCTAssertEqual(json["speakers"] as? [String], ["Asha", "Them"])
        XCTAssertNil(PandaNotesSync.transcriptJSON([line(n, .me, "   ", at: 0)]), "nothing was said")
    }

    /// A transcript over the limit is cut: what fits, the cut turn ending in "…", and `truncated`.
    func testALongTranscriptIsCutToTheLimit() throws {
        let n = note()
        let lines = (0..<200).map { i in
            line(n, i % 2 == 0 ? .me : .them, String(repeating: "word\(i) ", count: 40), at: i * 10)
        }
        let json = try XCTUnwrap(PandaNotesSync.transcriptJSON(lines, limit: 20_000))
        let size = try JSONSerialization.data(withJSONObject: json).count
        XCTAssertLessThanOrEqual(size, 20_000)
        XCTAssertGreaterThan(size, 19_000, "fills the room it has")
        XCTAssertEqual(json["truncated"] as? Bool, true)
        let turns = try XCTUnwrap(json["turns"] as? [[String: String]])
        XCTAssertLessThan(turns.count, 200)
        XCTAssertTrue(turns.last?["text"]?.hasSuffix("…") ?? false)
        XCTAssertEqual(turns.first?["text"], lines[0].text.trimmingCharacters(in: .whitespaces))

        let whole = try XCTUnwrap(PandaNotesSync.transcriptJSON(lines))
        XCTAssertEqual(whole["truncated"] as? Bool, false)
        XCTAssertEqual((whole["turns"] as? [Any])?.count, 200)
    }

    /// A recording whose AI notes didn't come (off, or the AI failed) still sends its transcript.
    func testAFinishedMeetingWithoutAINotesStillSendsItsTranscript() async throws {
        let sync = makeSync()
        let n = note(ai: nil)
        transcripts[n.id] = [line(n, .me, "Quick check-in.", at: 0)]
        sync.noteSaved(n)
        await sync.waitForScheduledFlush()

        let object = try XCTUnwrap(calls("UpsertPandaNote").first?.variables["object"] as? [String: Any])
        XCTAssertEqual(object["body_md"] as? String, "")
        let transcript = try XCTUnwrap(object["transcript"] as? [String: Any])
        XCTAssertEqual(transcript["turns"] as? [[String: String]], [["at": "00:00", "speaker": "Me", "text": "Quick check-in."]])
    }

    func testNotesWithoutAINotesStayLocal() async {
        let sync = makeSync()
        sync.noteSaved(note(ai: nil))
        sync.noteSaved(note(ai: "   "))
        await sync.waitForScheduledFlush()
        XCTAssertTrue(calls("UpsertPandaNote").isEmpty)
    }

    func testAFailedUploadIsRetried() async {
        StubAuthServer.responses["UpsertPandaNote"] = (200, #"{"errors":[{"message":"field 'insert_karlo_panda_notes_one' not found"}]}"#)
        let sync = makeSync()
        sync.noteSaved(note())
        await sync.waitForScheduledFlush()
        XCTAssertEqual(calls("UpsertPandaNote").count, 1)

        // The table exists now: the queued note goes out on the next flush.
        StubAuthServer.responses["UpsertPandaNote"] = (200, #"{"data":{"insert_karlo_panda_notes_one":{"id":"x"}}}"#)
        await sync.flush()
        XCTAssertEqual(calls("UpsertPandaNote").count, 2)
        await sync.flush()
        XCTAssertEqual(calls("UpsertPandaNote").count, 2, "nothing left to send")
    }

    func testDeletingASentNoteSoftDeletesIt() async throws {
        let sync = makeSync()
        let sent = note()
        sync.noteSaved(sent)
        await sync.waitForScheduledFlush()

        let neverSent = note(ai: nil)
        notes[sent.id] = nil
        notes[neverSent.id] = nil
        sync.notesDeleted([sent.id, neverSent.id])
        await sync.waitForScheduledFlush()

        let deletes = calls("SoftDeletePandaNote")
        XCTAssertEqual(deletes.count, 1)
        XCTAssertEqual(deletes.first?.variables["id"] as? String, sent.id.uuidString.lowercased())
    }

    func testTurnedOffSendsNoNotesButStillDeletes() async {
        let sync = makeSync()
        let sent = note()
        sync.noteSaved(sent)
        await sync.waitForScheduledFlush()

        enabled = false
        sync.noteSaved(note())
        await sync.waitForScheduledFlush()
        XCTAssertEqual(calls("UpsertPandaNote").count, 1)

        sync.notesDeleted([sent.id])
        await sync.waitForScheduledFlush()
        XCTAssertEqual(calls("SoftDeletePandaNote").count, 1)
    }

    func testSigningOutDropsTheQueue() async {
        StubAuthServer.responses["UpsertPandaNote"] = (503, "{}")
        let sync = makeSync()
        sync.noteSaved(note())
        await sync.waitForScheduledFlush()
        XCTAssertEqual(calls("UpsertPandaNote").count, 1)

        account.signOut()
        await Task.yield()
        // Someone else signs in on this Mac: the first account's queue must not go to them.
        StubAuthServer.responses["UpsertPandaNote"] = (200, #"{"data":{"insert_karlo_panda_notes_one":{"id":"x"}}}"#)
        account.completeSignIn(AuthSession(authToken: "tok-B", refreshToken: "rt", userId: "user-B",
                                           phone: "+919999999999", tokenExpiry: Date().addingTimeInterval(3600)))
        await Task.yield()
        await sync.flush()
        XCTAssertEqual(calls("UpsertPandaNote").count, 1)
    }

    func testPlainText() {
        XCTAssertEqual(PandaNotesSync.plainText(title: "T", markdown: "# Head\n\n1. First *step*\n- [x] Done `code`\n> quote [link](http://x)"),
                       "T\nHead\nFirst step\nDone code\nquote link")
    }
}
