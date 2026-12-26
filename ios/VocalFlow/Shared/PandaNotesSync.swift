import Combine
import CryptoKit
import Foundation
import UIKit

// iOS copy of Sources/VocalFlow/PandaNotesSync.swift: retries when the app comes to the
// foreground instead of when the Mac wakes. Same mutations, queue, fingerprints and owner reset.

/// Sends each meeting's AI notes to the signed-in account's `karlo_panda_notes` table on the
/// Subspace Hasura (the database Oplo/Karlo uses), so Oplo's MCP can read a day's meeting
/// notes. The table and its Hasura permissions are set up on the Oplo side.
///
/// - Only the title, meeting time and AI notes (Markdown) leave the device — never the transcript,
///   the user's own typed notes or audio.
/// - Writes only to `karlo_panda_notes`, only with the user's own login token (Hasura sets
///   `user_id` from it). No admin secret, no other Oplo table.
/// - One row per AgentPanda note (`id` = the note's id): (re)generating or editing the AI notes
///   updates that row; deleting the note in AgentPanda soft-deletes it (`deleted_at`, like
///   `karlo_notes`).
/// - Work that fails (offline, or before the table exists) stays queued and is retried at
///   launch, when the app comes to the foreground, on sign-in and after the next change. Signing out or switching accounts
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
    private let debounce: TimeInterval

    private var flushing = false
    private var scheduled: Task<Void, Never>?
    private var observers: [AnyCancellable] = []
    private var foregroundObserver: NSObjectProtocol?

    private enum Key {
        static let pending = "zibi_notes_sync_pending"           // [note id: "upsert" | "delete"]
        static let fingerprints = "zibi_notes_sync_fingerprints" // [note id: hash of what was last sent]
        static let owner = "zibi_notes_sync_user"                // the account the two above belong to
    }

    init(account: AccountManager, endpoint: URL = PandaNotesSync.defaultEndpoint, session: URLSession = .shared,
         defaults: UserDefaults = .standard, debounce: TimeInterval = 3,
         isEnabled: @escaping () -> Bool, loadNote: @escaping (UUID) -> Note?) {
        self.account = account
        self.endpoint = endpoint
        self.session = session
        self.defaults = defaults
        self.debounce = debounce
        self.isEnabled = isEnabled
        self.loadNote = loadNote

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
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.flush() }
        }
    }

    // MARK: - Events from NotesStore

    /// A note was saved. Queues an upload when its AI notes (or title / times) changed since the
    /// last one that went out.
    func noteSaved(_ note: Note) {
        guard isEnabled(), Self.hasAINotes(note) else { return }
        guard pending[note.id] != nil || fingerprints[note.id] != Self.fingerprint(note) else { return }
        setPending(note.id, .upsert)
        scheduleFlush()
    }

    /// Notes were deleted on this iPhone: soft-delete the ones that were sent.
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
                    guard let note = loadNote(id), Self.hasAINotes(note) else {
                        // Gone or emptied meanwhile: remove what was sent, if anything.
                        setPending(id, fingerprints[id] != nil ? .delete : nil)
                        continue
                    }
                    try await upsert(note)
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

    private func upsert(_ note: Note) async throws {
        let data = try await gql("""
            mutation UpsertPandaNote($object: karlo_panda_notes_insert_input!) {
              insert_karlo_panda_notes_one(
                object: $object,
                on_conflict: {
                  constraint: karlo_panda_notes_pkey,
                  update_columns: [title, body_md, body_text, meeting_started_at, meeting_ended_at, duration_seconds, deleted_at, updated_at]
                }
              ) { id }
            }
            """, ["object": Self.row(for: note, now: Date())])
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
    static func row(for note: Note, now: Date) -> [String: Any] {
        let markdown = (note.enhancedNotes ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let title = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let started = note.startedAt ?? note.createdAt
        var row: [String: Any] = [
            "id": note.id.uuidString.lowercased(),
            "title": title,
            "body_md": markdown,
            "body_text": plainText(title: title, markdown: markdown),
            "meeting_started_at": timestamp(started),
            "meeting_ended_at": note.endedAt.map(timestamp) ?? NSNull(),
            "duration_seconds": NSNull(),
            "deleted_at": NSNull(),
            "updated_at": timestamp(now),
        ]
        if let ended = note.endedAt, ended >= started {
            row["duration_seconds"] = Int(ended.timeIntervalSince(started).rounded())
        }
        return row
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
