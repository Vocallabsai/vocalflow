import AppKit
import Combine
import CryptoKit
import Foundation

/// Sends each meeting's AI notes and transcript to the signed-in account's `karlo_panda_notes`
/// table on the Subspace Hasura (the database Oplo/Karlo uses), so Oplo's MCP can read a day's
/// meetings. The table and its Hasura permissions are set up on the Oplo side.
///
/// - The title, meeting time, AI notes (Markdown) and the transcript (JSON of who said what and
///   when, `transcript` jsonb column; see `transcriptJSON`; the user asked for it on 2026-12-16),
///   plus who came to a Google Meet call and when (`attendanceJSON`, 2026-12-28), leave the Mac — never the user's own typed notes or audio.
/// - Writes only to `karlo_panda_notes`, only with the user's own login token (Hasura sets
///   `user_id` from it). No admin secret, no other Oplo table.
/// - One row per AgentPanda note (`id` = the note's id): (re)generating or editing the AI notes
///   updates that row; deleting the note in AgentPanda soft-deletes it (`deleted_at`, like
///   `karlo_notes`).
/// - Work that fails (offline, or before the table exists) stays queued and is retried at
///   launch, on wake, on sign-in and after the next change. Signing out or switching accounts
///   drops the queue so one person's notes never go to another's account.
@MainActor
final class PandaNotesSync {
    nonisolated static let defaultEndpoint = URL(string: "https://db.subspace.money/v1/graphql")!
    static let table = "karlo_panda_notes"

    private enum Op: String { case upsert, delete }

    private let account: AccountManager
    private let endpoint: URL
    private let session: URLSession
    private let defaults: UserDefaults
    /// The "Send AI notes to your account" setting. Deletes go out even when it's off.
    private let isEnabled: () -> Bool
    private let loadNote: (UUID) -> Note?
    /// The note's transcript lines (from NotesStore's database).
    private let loadTranscript: (UUID) async -> [TranscriptSegment]
    /// The name in Settings → Profile: who "Me" is when Google Meet didn't say.
    private let myName: () -> String
    private let debounce: TimeInterval

    private var flushing = false
    private var scheduled: Task<Void, Never>?
    private var observers: [AnyCancellable] = []
    private var wakeObserver: NSObjectProtocol?

    private enum Key {
        static let pending = "zibi_notes_sync_pending"           // [note id: "upsert" | "delete"]
        static let fingerprints = "zibi_notes_sync_fingerprints" // [note id: hash of what was last sent]
        static let owner = "zibi_notes_sync_user"                // the account the two above belong to
    }

    init(account: AccountManager, endpoint: URL = PandaNotesSync.defaultEndpoint, session: URLSession = .shared,
         defaults: UserDefaults = .standard, debounce: TimeInterval = 3,
         isEnabled: @escaping () -> Bool, loadNote: @escaping (UUID) -> Note?,
         loadTranscript: @escaping (UUID) async -> [TranscriptSegment] = { _ in [] },
         myName: @escaping () -> String = { "" }) {
        self.account = account
        self.endpoint = endpoint
        self.session = session
        self.defaults = defaults
        self.debounce = debounce
        self.isEnabled = isEnabled
        self.loadNote = loadNote
        self.loadTranscript = loadTranscript
        self.myName = myName

        adopt(account.session)
        account.$session
            .dropFirst()
            .sink { [weak self] session in
                // $session publishes before the property changes; read the new value from the event.
                Task { @MainActor in
                    self?.adopt(session)
                    if session != nil { await self?.flush() }
                }
            }
            .store(in: &observers)
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.flush() }
        }
    }

    // MARK: - Events from NotesStore

    /// A note was saved. Queues an upload when its AI notes (or title / times) changed since the
    /// last one that went out. A finished recording goes up even without AI notes, for its
    /// transcript (the transcript is complete by the time the recording's end is saved).
    func noteSaved(_ note: Note) {
        guard isEnabled(), Self.hasAINotes(note) || note.endedAt != nil else { return }
        guard pending[note.id] != nil || fingerprints[note.id] != Self.fingerprint(note) else { return }
        setPending(note.id, .upsert)
        scheduleFlush()
    }

    /// Notes were deleted on this Mac: soft-delete the ones that were sent.
    func notesDeleted(_ ids: [UUID]) {
        for id in ids {
            if fingerprints[id] != nil {
                setPending(id, .delete)
            } else {
                setPending(id, nil) // never went out: nothing to remove
            }
        }
        scheduleFlush(after: 0)
    }

    // MARK: - Sending

    /// Sends what's queued; stops at the first failure and keeps the rest for later.
    func flush() async {
        guard !flushing, account.isSignedIn else { return }
        flushing = true
        defer { flushing = false }

        for (id, op) in pending {
            do {
                switch op {
                case .upsert:
                    guard isEnabled() else { continue }
                    let note = loadNote(id)
                    var transcript: [String: Any]?
                    if let note {
                        transcript = Self.transcriptJSON(await loadTranscript(id),
                                                         me: note.selfName ?? myName(),
                                                         participants: note.participants ?? [])
                    }
                    guard let note, Self.hasAINotes(note) || transcript != nil else {
                        // Gone or emptied meanwhile: remove what was sent, if anything.
                        setPending(id, fingerprints[id] != nil ? .delete : nil)
                        continue
                    }
                    try await upsert(note, transcript: transcript)
                    setFingerprint(id, Self.fingerprint(note))
                    setPending(id, nil)
                case .delete:
                    try await softDelete(id)
                    setFingerprint(id, nil)
                    setPending(id, nil)
                }
            } catch {
                NSLog("[notes-sync] %@ %@ failed, will retry: %@", op.rawValue, id.uuidString, error.localizedDescription)
                return
            }
        }
    }

    /// Waits for a flush that's been scheduled (tests).
    func waitForScheduledFlush() async { await scheduled?.value }

    private func scheduleFlush(after delay: TimeInterval? = nil) {
        scheduled?.cancel()
        let wait = delay ?? debounce
        scheduled = Task { [weak self] in
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            await self?.flush()
        }
    }

    private func upsert(_ note: Note, transcript: [String: Any]?) async throws {
        // A team workspace's note carries its workspace_id, so teammates see it. Other notes
        // leave the column out, as before workspaces (an account without the column's permission
        // still syncs).
        let team = note.workspaceID.flatMap { WorkspaceDirectory.shared.isTeam($0) ? $0 : nil }
        let workspaceColumn = team == nil ? "" : ", workspace_id"
        let attendanceColumn = (note.attendance ?? []).isEmpty ? "" : ", attendance" // as in `row`
        let data = try await gql("""
            mutation UpsertPandaNote($object: karlo_panda_notes_insert_input!) {
              insert_karlo_panda_notes_one(
                object: $object,
                on_conflict: {
                  constraint: karlo_panda_notes_pkey,
                  update_columns: [title, body_md, body_text, transcript, meeting_started_at, meeting_ended_at, duration_seconds, deleted_at, updated_at\(workspaceColumn)\(attendanceColumn)]
                }
              ) { id }
            }
            """, ["object": Self.row(for: note, transcript: transcript, now: Date(), teamWorkspace: team)])
        // null: the row exists but isn't this account's (Hasura's check refused it).
        guard (data["insert_karlo_panda_notes_one"] as? [String: Any])?["id"] != nil else {
            throw GraphQLRequestError(message: "The note wasn't saved")
        }
    }

    private func softDelete(_ id: UUID) async throws {
        let now = Self.timestamp(Date())
        _ = try await gql("""
            mutation SoftDeletePandaNote($id: uuid!, $now: timestamptz!) {
              update_karlo_panda_notes(where: {id: {_eq: $id}}, _set: {deleted_at: $now, updated_at: $now}) { affected_rows }
            }
            """, ["id": id.uuidString.lowercased(), "now": now])
    }

    private func gql(_ query: String, _ variables: [String: Any]) async throws -> [String: Any] {
        guard let token = await account.freshToken() else { throw GraphQLRequestError(message: "Signed out") }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        let (body, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        if let message = (json?["errors"] as? [[String: Any]])?.first?["message"] as? String {
            throw GraphQLRequestError(message: message)
        }
        guard (200..<300).contains(status), let data = json?["data"] as? [String: Any] else {
            throw GraphQLRequestError(message: "Request failed (\(status))")
        }
        return data
    }

    // MARK: - The row (internal for tests)

    /// The columns AgentPanda writes. `user_id`, `created_at` and `source` come from Hasura / defaults.
    static func row(for note: Note, transcript: [String: Any]? = nil, now: Date,
                    teamWorkspace: UUID? = nil) -> [String: Any] {
        let markdown = (note.enhancedNotes ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let title = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let started = note.startedAt ?? note.createdAt
        var row: [String: Any] = [
            "id": note.id.uuidString.lowercased(),
            "title": title,
            "body_md": markdown,
            "body_text": plainText(title: title, markdown: markdown),
            "transcript": transcript ?? NSNull(),
            "meeting_started_at": timestamp(started),
            "meeting_ended_at": note.endedAt.map(timestamp) ?? NSNull(),
            "duration_seconds": NSNull(),
            "deleted_at": NSNull(),
            "updated_at": timestamp(now),
        ]
        if let ended = note.endedAt, ended >= started {
            row["duration_seconds"] = Int(ended.timeIntervalSince(started).rounded())
        }
        if let attendance = attendanceJSON(note.attendance ?? []) { row["attendance"] = attendance }
        if let teamWorkspace { row["workspace_id"] = teamWorkspace.uuidString.lowercased() }
        return row
    }

    /// Who came to the call, as the `attendance` column's JSON, or nil when the call gave no names
    /// (the shape is in scripts/sql/karlo_panda_notes_attendance.sql). It goes up in the note's own
    /// upload, so it costs the server no request of its own.
    static func attendanceJSON(_ people: [Attendee]) -> [String: Any]? {
        guard !people.isEmpty else { return nil }
        func json(stays: Bool) -> [String: Any] {
            ["version": 1, "count": people.count, "people": people.prefix(1000).compactMap { person -> [String: Any]? in
                guard let first = person.stays.first, let last = person.stays.last else { return nil }
                let seconds = person.stays.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }
                var entry: [String: Any] = [
                    "name": String(person.name.prefix(200)), "me": person.isMe,
                    "joined_at": timestamp(first.start), "ended_at": timestamp(last.end),
                    "status": last.ending.rawValue, "minutes": Int((seconds / 60).rounded()),
                ]
                if stays {
                    entry["stays"] = person.stays.map {
                        ["from": timestamp($0.start), "to": timestamp($0.end), "status": $0.ending.rawValue]
                    }
                }
                return entry
            }]
        }
        // The column refuses more than 1 MB, and a refused note would hold up the ones behind it.
        let full = json(stays: true)
        let size = (try? JSONSerialization.data(withJSONObject: full))?.count ?? .max
        return size <= 700_000 ? full : json(stays: false)
    }

    /// Title and notes without Markdown syntax, for search (like `karlo_notes.body_text`).
    static func plainText(title: String, markdown: String) -> String {
        var lines = [title]
        for raw in markdown.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            line = line.replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: #"^([-*+]|\d+[.)])\s+(\[[ xX]\]\s+)?"#, with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: #"^>\s?"#, with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            line = line.replacingOccurrences(of: #"(\*\*|__|`|~~)"#, with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: #"(?<![\w*])[*_](?=\S)(.+?)(?<=\S)[*_](?![\w*])"#, with: "$1", options: .regularExpression)
            if !line.isEmpty { lines.append(line) }
        }
        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// The most transcript JSON one row carries, in bytes (about five hours of talk). The column's
    /// own check allows 1,000,000. Longer meetings are cut (the mentor asked for truncation).
    nonisolated static let transcriptByteLimit = 500_000

    /// The transcript as the `transcript` column's JSON, or nil when nothing was said:
    ///
    ///     {"version": 1,
    ///      "speakers": ["Sneha", "Riya"],               // who spoke, in order of their first turn
    ///      "participants": ["Sneha", "Riya", "Amit"],   // Google Meet's list with the user; else []
    ///      "turns": [{"at": "00:05", "speaker": "Sneha", "text": "…"}, …],
    ///      "truncated": false}
    ///
    /// One turn per run of the same speaker (`NoteEnhancer.turns`), `at` from the recording's
    /// start. The user's own lines say `me` (their name in the Meet call, else their profile name)
    /// or "Me"; everyone else has Meet's names where the extension gave them, else "Speaker 2" or
    /// "Them". When the JSON would pass `limit` bytes, the turn that doesn't fit is cut and later
    /// ones are left out, and `truncated` is true.
    static func transcriptJSON(_ segments: [TranscriptSegment], me: String = "", participants: [String] = [],
                               limit: Int = transcriptByteLimit) -> [String: Any]? {
        let myName = SpeakerNamer.clean(me)
        let turns = NoteEnhancer.turns(from: segments).map { turn -> (speaker: String, at: String, text: String) in
            let speaker = turn.speaker == .me && turn.name.isEmpty && !myName.isEmpty ? myName : turn.label
            return (speaker, NoteEnhancer.timestamp(ms: turn.startMs), turn.text)
        }
        guard !turns.isEmpty else { return nil }

        var people: [String] = []
        if !participants.isEmpty {
            for name in [myName] + participants.map(SpeakerNamer.clean)
            where !name.isEmpty && !people.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                people.append(name)
            }
        }
        func ordered(_ names: [String]) -> [String] {
            var seen: [String] = []
            for name in names where !seen.contains(name) { seen.append(name) }
            return seen
        }
        func bytes(_ object: Any) -> Int {
            (try? JSONSerialization.data(withJSONObject: object))?.count ?? 0
        }
        func item(_ turn: (speaker: String, at: String, text: String), text: String? = nil) -> [String: Any] {
            ["at": turn.at, "speaker": turn.speaker, "text": text ?? turn.text]
        }

        // Room for the turns: the limit minus everything else (with every speaker, an upper bound).
        var room = limit - bytes(["version": 1, "speakers": ordered(turns.map(\.speaker)),
                                  "participants": people, "turns": [], "truncated": true] as [String: Any])
        var kept: [[String: Any]] = []
        var spoke: [String] = []
        var truncated = false
        for turn in turns {
            let cost = bytes(item(turn)) + 1 // + the comma between turns
            if cost <= room {
                room -= cost
                kept.append(item(turn))
                spoke.append(turn.speaker)
                continue
            }
            truncated = true
            // Keep as much of this turn's text as fits (longest prefix, found by halving).
            var low = 0, high = turn.text.count
            while low < high {
                let mid = (low + high + 1) / 2
                if bytes(item(turn, text: String(turn.text.prefix(mid)) + "…")) + 1 <= room { low = mid } else { high = mid - 1 }
            }
            if low > 0 {
                kept.append(item(turn, text: String(turn.text.prefix(low)) + "…"))
                spoke.append(turn.speaker)
            }
            break
        }
        guard !kept.isEmpty else { return nil }
        return ["version": 1, "speakers": ordered(spoke), "participants": people,
                "turns": kept, "truncated": truncated]
    }

    static func timestamp(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }

    static func hasAINotes(_ note: Note) -> Bool {
        !(note.enhancedNotes ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// What was sent, so an unchanged save sends nothing.
    static func fingerprint(_ note: Note) -> String {
        let parts = [note.title, note.enhancedNotes ?? "",
                     note.startedAt.map { String($0.timeIntervalSince1970) } ?? "",
                     note.endedAt.map { String($0.timeIntervalSince1970) } ?? ""]
        let digest = SHA256.hash(data: Data(parts.joined(separator: "\u{1F}").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Queue state (UserDefaults, scoped to one account)

    private var pending: [UUID: Op] {
        let raw = defaults.dictionary(forKey: Key.pending) as? [String: String] ?? [:]
        return Dictionary(uniqueKeysWithValues: raw.compactMap { k, v in
            guard let id = UUID(uuidString: k), let op = Op(rawValue: v) else { return nil }
            return (id, op)
        })
    }

    private func setPending(_ id: UUID, _ op: Op?) {
        var raw = defaults.dictionary(forKey: Key.pending) as? [String: String] ?? [:]
        raw[id.uuidString] = op?.rawValue
        defaults.set(raw, forKey: Key.pending)
    }

    private var fingerprints: [UUID: String] {
        let raw = defaults.dictionary(forKey: Key.fingerprints) as? [String: String] ?? [:]
        return Dictionary(uniqueKeysWithValues: raw.compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
    }

    private func setFingerprint(_ id: UUID, _ value: String?) {
        var raw = defaults.dictionary(forKey: Key.fingerprints) as? [String: String] ?? [:]
        raw[id.uuidString] = value
        defaults.set(raw, forKey: Key.fingerprints)
    }

    /// Keeps the queue only for the account it was built for.
    private func adopt(_ session: AuthSession?) {
        let owner = defaults.string(forKey: Key.owner)
        guard let session else {
            if owner != nil { reset() }
            return
        }
        if owner != session.userId {
            reset()
            defaults.set(session.userId, forKey: Key.owner)
        }
    }

    private func reset() {
        scheduled?.cancel()
        defaults.removeObject(forKey: Key.pending)
        defaults.removeObject(forKey: Key.fingerprints)
        defaults.removeObject(forKey: Key.owner)
    }
}
