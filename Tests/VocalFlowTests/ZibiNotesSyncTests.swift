import XCTest
@testable import VocalFlow

@MainActor
final class ZibiNotesSyncTests: XCTestCase {
    private var defaults: UserDefaults!
    private var account: AccountManager!
    private var notes: [UUID: Note] = [:]
    private var enabled = true

    override func setUp() async throws {
        StubAuthServer.reset()
        defaults = UserDefaults(suiteName: "ZibiNotesSyncTests-\(UUID().uuidString)")
        let auth = SubspaceAuthService(endpoint: URL(string: "https://auth.test/v1/graphql")!,
                                       session: StubAuthServer.session())
        account = AccountManager(auth: auth, storage: InMemoryKeychain())
        account.completeSignIn(AuthSession(authToken: "tok-A", refreshToken: "rt", userId: "user-A",
                                           phone: "+919876543210", tokenExpiry: Date().addingTimeInterval(3600)))
        notes = [:]
        enabled = true
        StubAuthServer.responses["UpsertZibiNote"] = (200, #"{"data":{"insert_karlo_zibi_notes_one":{"id":"x"}}}"#)
        StubAuthServer.responses["SoftDeleteZibiNote"] = (200, #"{"data":{"update_karlo_zibi_notes":{"affected_rows":1}}}"#)
    }

    private func makeSync() -> ZibiNotesSync {
        ZibiNotesSync(account: account, endpoint: URL(string: "https://db.test/v1/graphql")!,
                      session: StubAuthServer.session(), defaults: defaults, debounce: 0,
                      isEnabled: { [unowned self] in self.enabled }, loadNote: { [unowned self] in self.notes[$0] })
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

        let call = try XCTUnwrap(calls("UpsertZibiNote").first)
        XCTAssertEqual(call.headers["Authorization"], "Bearer tok-A")
        let object = try XCTUnwrap(call.variables["object"] as? [String: Any])
        XCTAssertEqual(object["id"] as? String, n.id.uuidString.lowercased())
        XCTAssertEqual(object["title"] as? String, "Weekly sync")
        XCTAssertEqual(object["body_md"] as? String, "## Decisions\n- **Launch** moves to Friday")
        XCTAssertEqual(object["body_text"] as? String, "Weekly sync\nDecisions\nLaunch moves to Friday")
        XCTAssertEqual(object["duration_seconds"] as? Int, 1440)
        XCTAssertNotNil(object["meeting_started_at"] as? String)
        // Only the AI notes leave the Mac: no user_id (Hasura sets it), no typed notes, no calendar id.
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
        XCTAssertEqual(calls("UpsertZibiNote").count, 1)

        var edited = n
        edited.enhancedNotes = "## Decisions\n- Launch moves to Monday"
        notes[n.id] = edited
        sync.noteSaved(edited)
        await sync.waitForScheduledFlush()
        XCTAssertEqual(calls("UpsertZibiNote").count, 2)
    }

    func testNotesWithoutAINotesStayLocal() async {
        let sync = makeSync()
        sync.noteSaved(note(ai: nil))
        sync.noteSaved(note(ai: "   "))
        await sync.waitForScheduledFlush()
        XCTAssertTrue(calls("UpsertZibiNote").isEmpty)
    }

    func testAFailedUploadIsRetried() async {
        StubAuthServer.responses["UpsertZibiNote"] = (200, #"{"errors":[{"message":"field 'insert_karlo_zibi_notes_one' not found"}]}"#)
        let sync = makeSync()
        sync.noteSaved(note())
        await sync.waitForScheduledFlush()
        XCTAssertEqual(calls("UpsertZibiNote").count, 1)

        // The table exists now: the queued note goes out on the next flush.
        StubAuthServer.responses["UpsertZibiNote"] = (200, #"{"data":{"insert_karlo_zibi_notes_one":{"id":"x"}}}"#)
        await sync.flush()
        XCTAssertEqual(calls("UpsertZibiNote").count, 2)
        await sync.flush()
        XCTAssertEqual(calls("UpsertZibiNote").count, 2, "nothing left to send")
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

        let deletes = calls("SoftDeleteZibiNote")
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
        XCTAssertEqual(calls("UpsertZibiNote").count, 1)

        sync.notesDeleted([sent.id])
        await sync.waitForScheduledFlush()
        XCTAssertEqual(calls("SoftDeleteZibiNote").count, 1)
    }

    func testSigningOutDropsTheQueue() async {
        StubAuthServer.responses["UpsertZibiNote"] = (503, "{}")
        let sync = makeSync()
        sync.noteSaved(note())
        await sync.waitForScheduledFlush()
        XCTAssertEqual(calls("UpsertZibiNote").count, 1)

        account.signOut()
        await Task.yield()
        // Someone else signs in on this Mac: the first account's queue must not go to them.
        StubAuthServer.responses["UpsertZibiNote"] = (200, #"{"data":{"insert_karlo_zibi_notes_one":{"id":"x"}}}"#)
        account.completeSignIn(AuthSession(authToken: "tok-B", refreshToken: "rt", userId: "user-B",
                                           phone: "+919999999999", tokenExpiry: Date().addingTimeInterval(3600)))
        await Task.yield()
        await sync.flush()
        XCTAssertEqual(calls("UpsertZibiNote").count, 1)
    }

    func testPlainText() {
        XCTAssertEqual(ZibiNotesSync.plainText(title: "T", markdown: "# Head\n\n1. First *step*\n- [x] Done `code`\n> quote [link](http://x)"),
                       "T\nHead\nFirst step\nDone code\nquote link")
    }
}
