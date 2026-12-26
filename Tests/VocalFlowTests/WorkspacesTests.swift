import XCTest
@testable import VocalFlow

/// Workspaces on the app's side (Workspaces.swift): reading the server, which notes show in the
/// open workspace, the requests sent, and team notes carrying their workspace when synced.
@MainActor
final class WorkspacesTests: XCTestCase {
    private let personal = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    private let side = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
    private let team = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
    private var defaults: UserDefaults!

    override func setUp() {
        defaults = UserDefaults(suiteName: "WorkspacesTests-\(UUID().uuidString)")
        StubWorkspaceServer.replies = [:]
        StubWorkspaceServer.requests = []
    }

    private var listJSON: String {
        """
        {"workspaces":[
          {"id":"\(team.uuidString.lowercased())","name":"Acme sales","kind":"team","role":"admin","members":3,"created_at":"2026-12-23T10:00:00Z"},
          {"id":"\(personal.uuidString.lowercased())","name":"Personal","kind":"personal","role":"admin","members":1,"created_at":"2026-12-01T10:00:00Z"},
          {"id":"\(side.uuidString.lowercased())","name":"Side project","kind":"personal","role":"admin","members":1,"created_at":"2026-12-10T10:00:00Z"}],
         "invitations":[{"id":"44444444-4444-4444-4444-444444444444","workspace_id":"55555555-5555-5555-5555-555555555555",
           "workspace_name":"Riya's team","role":"member","invited_by_name":"Riya","created_at":"2026-12-23T10:00:00Z","expires_at":"2026-12-30T10:00:00Z"}]}
        """
    }

    private func makeStore() -> WorkspaceStore {
        let backend = PandaBackend(baseURL: URL(string: "https://api.test")!)
        backend.configure(token: { "token" })
        let service = WorkspaceService(backend: backend, session: StubWorkspaceServer.session())
        return WorkspaceStore(service: service, defaults: defaults)
    }

    private func note(in workspace: UUID?) -> Note {
        var n = Note.newLocal()
        n.workspaceID = workspace
        return n
    }

    // MARK: - Store

    func testRefreshOrdersPersonalFirstAndOpensTheFirstPersonal() async {
        StubWorkspaceServer.replies["/panda/workspaces"] = (200, listJSON)
        let store = makeStore()
        await store.refresh(name: "Sneha Mishra")
        XCTAssertEqual(store.workspaces.map(\.name), ["Personal", "Side project", "Acme sales"])
        XCTAssertEqual(store.current?.id, personal)
        XCTAssertEqual(store.invitations.first?.invitedByName, "Riya")
        XCTAssertTrue(WorkspaceDirectory.shared.isTeam(team))
        XCTAssertFalse(WorkspaceDirectory.shared.isTeam(personal))
        // (Earlier tests' background loads may land here too, so look for this request by path.)
        let sent = StubWorkspaceServer.requests.last { $0.url?.path == "/panda/workspaces" }
        XCTAssertEqual(URLComponents(url: sent!.url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, "Sneha Mishra")
    }

    func testNotesShowOnlyInTheirWorkspace() async {
        StubWorkspaceServer.replies["/panda/workspaces"] = (200, listJSON)
        let store = makeStore()
        // Before the list loads, everything shows, as before workspaces.
        XCTAssertTrue(store.contains(note(in: team)))
        await store.refresh(name: "")

        // The first personal workspace: old notes, its own, and notes of workspaces that are gone.
        XCTAssertTrue(store.contains(note(in: nil)))
        XCTAssertTrue(store.contains(note(in: personal)))
        XCTAssertTrue(store.contains(note(in: UUID())))
        XCTAssertFalse(store.contains(note(in: team)))
        XCTAssertFalse(store.contains(note(in: side)))

        StubWorkspaceServer.replies["/panda/workspaces/\(team.uuidString.lowercased())/notes"] = (200, #"{"notes":[]}"#)
        store.select(team)
        XCTAssertTrue(store.contains(note(in: team)))
        XCTAssertFalse(store.contains(note(in: nil)))
        XCTAssertFalse(store.contains(note(in: personal)))
        XCTAssertFalse(store.contains(note(in: UUID())))
        XCTAssertEqual(store.workspaceForNewNotes, team)
    }

    func testTheOpenWorkspaceIsRemembered() async {
        StubWorkspaceServer.replies["/panda/workspaces"] = (200, listJSON)
        let first = makeStore()
        await first.refresh(name: "")
        first.select(side)
        let again = makeStore()
        await again.refresh(name: "")
        XCTAssertEqual(again.current?.id, side)
    }

    func testTeamNotesLoadForATeam() async {
        StubWorkspaceServer.replies["/panda/workspaces"] = (200, listJSON)
        StubWorkspaceServer.replies["/panda/workspaces/\(team.uuidString.lowercased())/notes"] = (200, """
        {"notes":[{"id":"66666666-6666-6666-6666-666666666666","title":"Pricing call","owner_id":"u2","owner_name":"Riya",
                   "started_at":"2026-12-23T09:00:00Z","ended_at":"2026-12-23T09:30:00Z","is_mine":false}]}
        """)
        let store = makeStore()
        await store.refresh(name: "")
        store.select(team)
        await store.loadTeamNotes()
        XCTAssertEqual(store.teamNotes.first?.ownerName, "Riya")
        XCTAssertFalse(store.teamNotes.first?.isMine ?? true)
    }

    func testInviteAndLeaveSendTheRightRequests() async {
        let teamKey = team.uuidString.lowercased()
        StubWorkspaceServer.replies["/panda/workspaces"] = (200, listJSON)
        StubWorkspaceServer.replies["/panda/workspaces/\(teamKey)/notes"] = (200, #"{"notes":[]}"#)
        StubWorkspaceServer.replies["/panda/workspaces/\(teamKey)/invitations"] = (201, """
        {"id":"77777777-7777-7777-7777-777777777777","phone":"+919876543210","name":"Arjun","role":"member","status":"pending",
         "created_at":"2026-12-23T10:00:00Z","expires_at":"2026-12-30T10:00:00Z"}
        """)
        StubWorkspaceServer.replies["/panda/workspaces/\(teamKey)/members/me-id"] = (204, "")
        let store = makeStore()
        await store.refresh(name: "")
        store.select(team)

        let problem = await store.invite(phone: "+91 98765 43210", name: "Arjun", role: "member")
        XCTAssertNil(problem)
        XCTAssertEqual(store.pendingInvites.first?.name, "Arjun")
        let invite = StubWorkspaceServer.requests.last { $0.url?.path.hasSuffix("/invitations") == true }
        XCTAssertEqual(invite?.httpMethod, "POST")
        let body = try? JSONSerialization.jsonObject(with: invite?.bodyData ?? Data()) as? [String: Any]
        XCTAssertEqual(body?["phone"] as? String, "+91 98765 43210")
        XCTAssertEqual(body?["role"] as? String, "member")

        let me = WorkspaceMember(userId: "me-id", name: "Sneha", phone: nil, role: "admin", addedAt: nil, isYou: true)
        let left = await store.remove(me)
        XCTAssertNil(left)
        XCTAssertEqual(StubWorkspaceServer.requests.last?.httpMethod, "DELETE")
        XCTAssertFalse(store.workspaces.contains { $0.id == team })
        XCTAssertEqual(store.current?.id, personal)
    }

    func testErrorsComeBackInPlainWords() async {
        let teamKey = team.uuidString.lowercased()
        StubWorkspaceServer.replies["/panda/workspaces"] = (200, listJSON)
        StubWorkspaceServer.replies["/panda/workspaces/\(teamKey)/notes"] = (200, #"{"notes":[]}"#)
        StubWorkspaceServer.replies["/panda/workspaces/\(teamKey)/invitations"] = (409, #"{"error_code":"already_invited","error":"x"}"#)
        let store = makeStore()
        await store.refresh(name: "")
        store.select(team)
        let problem = await store.invite(phone: "+919876543210", name: nil, role: "member")
        XCTAssertEqual(problem, "Already invited.")
        XCTAssertEqual(WorkspaceError(status: 409, code: "last_admin", message: "").userMessage, "Make someone else an admin first.")
        XCTAssertEqual(WorkspaceError(status: 403, code: "wrong_person", message: "").userMessage, "This invite is for another number.")
        XCTAssertEqual(WorkspaceError(status: 403, code: "enterprise_only", message: "").userMessage, "Teams come with Enterprise.")
    }

    func testTeamNoteDetailDecodesItsTranscript() throws {
        let json = """
        {"id":"66666666-6666-6666-6666-666666666666","title":"Pricing call","owner_name":"Riya",
         "started_at":"2026-12-23T09:00:00Z","ended_at":null,"body_md":"## Decisions\\n- Ship Friday",
         "transcript":{"version":1,"speakers":["Riya"],"participants":[],"turns":[{"at":"00:05","speaker":"Riya","text":"Hi"}],"truncated":false}}
        """
        let detail = try BillingService.decoder.decode(TeamNoteDetail.self, from: Data(json.utf8))
        XCTAssertEqual(detail.transcript?.turns?.first?.speaker, "Riya")
        XCTAssertEqual(detail.bodyMd?.contains("Ship Friday"), true)
    }

    // MARK: - Notes

    func testNewNotesAreFiledInTheOpenWorkspace() async {
        let store = NotesStore(databaseURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("workspaces-\(UUID().uuidString).sqlite"))
        store.workspaceForNewNotes = { [team] in team }
        let made = await store.createNote()
        XCTAssertEqual(made.workspaceID, team)
    }

    func testNoteWorkspaceSurvivesEncoding() throws {
        var n = Note.newLocal()
        n.workspaceID = team
        let back = try JSONDecoder().decode(Note.self, from: JSONEncoder().encode(n))
        XCTAssertEqual(back.workspaceID, team)
        // Notes saved before workspaces have no key at all.
        let old = #"{"id":"\#(UUID().uuidString)","title":"Old","user_notes":"","created_at":0,"updated_at":0}"#
        XCTAssertNil(try JSONDecoder().decode(Note.self, from: Data(old.utf8)).workspaceID)
    }

    func testOnlyTeamNotesUploadTheirWorkspace() {
        let n = note(in: team)
        let teamRow = PandaNotesSync.row(for: n, now: Date(), teamWorkspace: team)
        XCTAssertEqual(teamRow["workspace_id"] as? String, team.uuidString.lowercased())
        let personalRow = PandaNotesSync.row(for: n, now: Date())
        XCTAssertNil(personalRow["workspace_id"])
    }
}

/// Answers by path and remembers every request (with its body).
final class StubWorkspaceServer: URLProtocol {
    nonisolated(unsafe) static var replies: [String: (Int, String)] = [:]
    nonisolated(unsafe) static var requests: [URLRequest] = []

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubWorkspaceServer.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var recorded = request
        if recorded.httpBody == nil, let stream = request.httpBodyStream {
            recorded.httpBody = Data(reading: stream)
        }
        Self.requests.append(recorded)
        let (status, body) = Self.replies[request.url?.path ?? ""] ?? (404, #"{"error_code":"not_found","error":"x"}"#)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private extension URLRequest {
    var bodyData: Data? { httpBody }
}

private extension Data {
    init(reading stream: InputStream) {
        self.init()
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            append(buffer, count: read)
        }
    }
}
