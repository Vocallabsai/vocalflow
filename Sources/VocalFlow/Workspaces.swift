import Foundation

// Workspaces, ColdPing-style (the user's request, 2026-12-23): every account has personal
// workspaces (just them) and may make or join team workspaces, whose members see the team's
// meeting notes. AgentPanda's server keeps them (superduperfast `panda/workspaces`, tables shaped like
// ColdPing's eh_workspaces: members and pending invitations in one jsonb list).
//
//   GET    /panda/workspaces[?name=]                       mine (a first "Personal" is made), my invitations
//   POST   /panda/workspaces                               {name, kind}
//   PATCH  /panda/workspaces/{id}                          {name}            admin
//   DELETE /panda/workspaces/{id}                                            admin
//   GET    /panda/workspaces/{id}/members                  members (+ invitations for admins)
//   POST   /panda/workspaces/{id}/invitations              {phone, name?, role}   admin, team only
//   DELETE /panda/workspaces/{id}/invitations/{inv}                          admin
//   POST   /panda/invitations/{inv}/accept | decline       the invited phone only
//   PATCH  /panda/workspaces/{id}/members/{user}           {role}            admin
//   DELETE /panda/workspaces/{id}/members/{user}           admin, or yourself to leave
//   GET    /panda/workspaces/{id}/notes[/{note}]           the team's meeting notes

// MARK: - Models

struct Workspace: Decodable, Identifiable, Equatable {
    let id: UUID
    let name: String
    /// "personal" or "team".
    let kind: String
    /// Your role in it: "admin" or "member".
    let role: String
    let members: Int
    let createdAt: Date?

    var isTeam: Bool { kind == "team" }
    var isAdmin: Bool { role == "admin" }
    /// The letter on its tile.
    var initial: String { name.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } ?? "W" }
}

/// An invitation to someone else's team, sent to your phone number.
struct WorkspaceInvite: Decodable, Identifiable, Equatable {
    let id: UUID
    let workspaceId: UUID
    let workspaceName: String
    let role: String
    let invitedByName: String?
    let createdAt: Date?
    let expiresAt: Date?
}

struct WorkspaceMember: Decodable, Identifiable, Equatable {
    let userId: String
    let name: String?
    let phone: String?
    let role: String
    let addedAt: Date?
    let isYou: Bool

    var id: String { userId }
    var displayName: String {
        let n = (name ?? "").trimmingCharacters(in: .whitespaces)
        if !n.isEmpty { return n }
        return phone.map(PhoneCountries.displayE164) ?? "Member"
    }
}

/// An invitation the workspace's admins sent and nobody has answered yet.
struct WorkspacePendingInvite: Decodable, Identifiable, Equatable {
    let id: UUID
    let phone: String
    let name: String?
    let role: String
    /// "pending" or "expired".
    let status: String
    let createdAt: Date?
    let expiresAt: Date?
}

struct TeamNoteSummary: Decodable, Identifiable, Equatable {
    let id: UUID
    let title: String
    let ownerId: String
    let ownerName: String?
    let startedAt: Date?
    let endedAt: Date?
    let isMine: Bool
}

struct TeamNoteDetail: Decodable, Equatable {
    struct Transcript: Decodable, Equatable {
        struct Turn: Decodable, Equatable {
            let at: String?
            let speaker: String?
            let text: String
        }
        let turns: [Turn]?
        let truncated: Bool?
    }

    let id: UUID
    let title: String
    let ownerName: String?
    let startedAt: Date?
    let endedAt: Date?
    let bodyMd: String?
    let transcript: Transcript?
}

private struct WorkspaceList: Decodable {
    let workspaces: [Workspace]
    let invitations: [WorkspaceInvite]
}

private struct MemberList: Decodable {
    let members: [WorkspaceMember]
    let invitations: [WorkspacePendingInvite]
}

private struct AcceptReply: Decodable { let workspace: Workspace }
private struct NoteList: Decodable { let notes: [TeamNoteSummary] }

// MARK: - Errors

struct WorkspaceError: Error, Equatable {
    let status: Int
    let code: String?
    let message: String

    /// A few plain words for the page.
    var userMessage: String {
        switch code {
        case "already_member": return "Already in this workspace."
        case "already_invited": return "Already invited."
        case "too_many": return "That's the limit for now."
        case "last_admin": return "Make someone else an admin first."
        case "last_workspace": return "You need at least one personal workspace."
        case "personal_workspace": return "Personal workspaces are just you."
        case "wrong_person": return "This invite is for another number."
        case "expired": return "This invite has expired."
        case "bad_request": return "Check the number and try again."
        case "enterprise_only": return "Teams come with Enterprise."
        default:
            if status == 401 { return "Your session ended. Sign in again." }
            if status == 404 { return "Not found." }
            return "Something went wrong. Try again."
        }
    }
}

// MARK: - Service

struct WorkspaceService {
    var backend: PandaBackend = .shared
    var session: URLSession = .shared

    func list(name: String) async throws -> (workspaces: [Workspace], invitations: [WorkspaceInvite]) {
        var query: [URLQueryItem] = []
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { query.append(URLQueryItem(name: "name", value: String(trimmed.prefix(120)))) }
        let reply: WorkspaceList = try await decode(send("panda/workspaces", query: query))
        return (reply.workspaces, reply.invitations)
    }

    func create(name: String, kind: String) async throws -> Workspace {
        try await decode(send("panda/workspaces", method: "POST", body: ["name": name, "kind": kind]))
    }

    func rename(_ id: UUID, to name: String) async throws -> Workspace {
        try await decode(send("panda/workspaces/\(key(id))", method: "PATCH", body: ["name": name]))
    }

    func archive(_ id: UUID) async throws {
        _ = try await send("panda/workspaces/\(key(id))", method: "DELETE")
    }

    func members(_ id: UUID) async throws -> (members: [WorkspaceMember], invitations: [WorkspacePendingInvite]) {
        let reply: MemberList = try await decode(send("panda/workspaces/\(key(id))/members"))
        return (reply.members, reply.invitations)
    }

    func invite(_ id: UUID, phone: String, name: String?, role: String) async throws -> WorkspacePendingInvite {
        var body: [String: Any] = ["phone": phone, "role": role]
        if let name, !name.isEmpty { body["name"] = name }
        return try await decode(send("panda/workspaces/\(key(id))/invitations", method: "POST", body: body))
    }

    func revoke(_ id: UUID, invitation: UUID) async throws {
        _ = try await send("panda/workspaces/\(key(id))/invitations/\(key(invitation))", method: "DELETE")
    }

    func setRole(_ id: UUID, user: String, role: String) async throws {
        _ = try await send("panda/workspaces/\(key(id))/members/\(user)", method: "PATCH", body: ["role": role])
    }

    func remove(_ id: UUID, user: String) async throws {
        _ = try await send("panda/workspaces/\(key(id))/members/\(user)", method: "DELETE")
    }

    func accept(_ invitation: UUID) async throws -> Workspace {
        let reply: AcceptReply = try await decode(send("panda/invitations/\(key(invitation))/accept", method: "POST", body: [:]))
        return reply.workspace
    }

    func decline(_ invitation: UUID) async throws {
        _ = try await send("panda/invitations/\(key(invitation))/decline", method: "POST", body: [:])
    }

    func notes(_ id: UUID) async throws -> [TeamNoteSummary] {
        let reply: NoteList = try await decode(send("panda/workspaces/\(key(id))/notes"))
        return reply.notes
    }

    func note(_ id: UUID, note: UUID) async throws -> TeamNoteDetail {
        try await decode(send("panda/workspaces/\(key(id))/notes/\(key(note))"))
    }

    private func key(_ id: UUID) -> String { id.uuidString.lowercased() }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        try BillingService.decoder.decode(T.self, from: data)
    }

    private func send(_ path: String, method: String = "GET", query: [URLQueryItem] = [],
                      body: [String: Any]? = nil) async throws -> Data {
        guard let token = await backend.token() else {
            throw WorkspaceError(status: 401, code: nil, message: "signed out")
        }
        var components = URLComponents(url: backend.baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw WorkspaceError(status: status, code: object?["error_code"] as? String,
                                 message: object?["error"] as? String ?? "HTTP \(status)")
        }
        return data
    }
}

// MARK: - Team list for sync

/// Which workspaces are teams, readable off the main actor: notes sync sends a note's
/// `workspace_id` only for team workspaces (personal notes upload as before).
final class WorkspaceDirectory: @unchecked Sendable {
    static let shared = WorkspaceDirectory()
    private let lock = NSLock()
    private var teams: Set<UUID> = []

    func isTeam(_ id: UUID) -> Bool { lock.withLock { teams.contains(id) } }
    func setTeams(_ ids: Set<UUID>) { lock.withLock { teams = ids } }
}

// MARK: - Store

/// The workspaces the account is in, which one is open, and the open one's members, invitations
/// and (for a team) its meeting notes. Until the server answers (or where it has no workspaces
/// yet) there's no open workspace and every note on this Mac shows, as before workspaces.
@MainActor
final class WorkspaceStore: ObservableObject {
    static let shared = WorkspaceStore()

    @Published private(set) var workspaces: [Workspace] = []
    @Published private(set) var invitations: [WorkspaceInvite] = []
    @Published private(set) var members: [WorkspaceMember] = []
    @Published private(set) var pendingInvites: [WorkspacePendingInvite] = []
    @Published private(set) var teamNotes: [TeamNoteSummary] = []
    @Published private(set) var currentID: UUID?

    private let service: WorkspaceService
    private let defaults: UserDefaults
    private static let currentKey = "current_workspace_id"

    init(service: WorkspaceService = WorkspaceService(), defaults: UserDefaults = .standard) {
        self.service = service
        self.defaults = defaults
        currentID = defaults.string(forKey: Self.currentKey).flatMap(UUID.init(uuidString:))
    }

    /// The open workspace; nil until the list has loaded.
    var current: Workspace? {
        workspaces.first { $0.id == currentID } ?? defaultPersonal
    }

    /// The first personal workspace: notes from before workspaces (and from workspaces you've left)
    /// live here.
    var defaultPersonal: Workspace? { workspaces.first { !$0.isTeam } }

    var personal: [Workspace] { workspaces.filter { !$0.isTeam } }
    var teams: [Workspace] { workspaces.filter(\.isTeam) }

    /// The workspace a new note is filed in.
    var workspaceForNewNotes: UUID? { current?.id }

    /// Whether a note on this Mac belongs in the open workspace.
    func contains(_ note: Note) -> Bool {
        guard let current else { return true }
        let isDefault = current.id == defaultPersonal?.id
        guard let id = note.workspaceID else { return isDefault }
        if id == current.id { return true }
        // Filed in a workspace that's gone (left or deleted): it stays visible in the default one.
        return isDefault && !workspaces.contains { $0.id == id }
    }

    func refresh(name: String) async {
        guard let reply = try? await service.list(name: name) else { return }
        apply(reply.workspaces)
        invitations = reply.invitations
        if current?.isTeam == true { await loadTeamNotes() }
    }

    func select(_ id: UUID) {
        guard workspaces.contains(where: { $0.id == id }) else { return }
        currentID = id
        defaults.set(id.uuidString, forKey: Self.currentKey)
        members = []
        pendingInvites = []
        teamNotes = []
        if current?.isTeam == true { Task { await loadTeamNotes() } }
    }

    /// Makes a workspace and opens it. Returns what went wrong, or nil.
    func create(name: String, kind: String) async -> String? {
        await attempt {
            let made = try await service.create(name: name, kind: kind)
            apply(workspaces + [made])
            select(made.id)
        }
    }

    func rename(to name: String) async -> String? {
        guard let current else { return nil }
        return await attempt {
            let renamed = try await service.rename(current.id, to: name)
            apply(workspaces.map { $0.id == renamed.id ? renamed : $0 })
        }
    }

    func deleteCurrent() async -> String? {
        guard let current else { return nil }
        return await attempt {
            try await service.archive(current.id)
            apply(workspaces.filter { $0.id != current.id })
            if let fallback = defaultPersonal { select(fallback.id) }
        }
    }

    func loadMembers() async {
        guard let current, let reply = try? await service.members(current.id) else { return }
        members = reply.members
        pendingInvites = reply.invitations
    }

    func invite(phone: String, name: String?, role: String) async -> String? {
        guard let current else { return nil }
        return await attempt {
            let sent = try await service.invite(current.id, phone: phone, name: name, role: role)
            pendingInvites.insert(sent, at: 0)
        }
    }

    func revoke(_ invite: WorkspacePendingInvite) async -> String? {
        guard let current else { return nil }
        return await attempt {
            try await service.revoke(current.id, invitation: invite.id)
            pendingInvites.removeAll { $0.id == invite.id }
        }
    }

    func setRole(_ member: WorkspaceMember, to role: String) async -> String? {
        guard let current else { return nil }
        return await attempt {
            try await service.setRole(current.id, user: member.userId, role: role)
            await loadMembers()
        }
    }

    /// Removes someone, or you (leaving the workspace).
    func remove(_ member: WorkspaceMember) async -> String? {
        guard let current else { return nil }
        return await attempt {
            try await service.remove(current.id, user: member.userId)
            if member.isYou {
                apply(workspaces.filter { $0.id != current.id })
                if let fallback = defaultPersonal { select(fallback.id) }
            } else {
                await loadMembers()
            }
        }
    }

    func accept(_ invite: WorkspaceInvite) async -> String? {
        await attempt {
            let joined = try await service.accept(invite.id)
            invitations.removeAll { $0.id == invite.id }
            apply(workspaces.filter { $0.id != joined.id } + [joined])
            select(joined.id)
        }
    }

    func decline(_ invite: WorkspaceInvite) async -> String? {
        await attempt {
            try await service.decline(invite.id)
            invitations.removeAll { $0.id == invite.id }
        }
    }

    func loadTeamNotes() async {
        guard let current, current.isTeam, let notes = try? await service.notes(current.id) else { return }
        guard current.id == self.current?.id else { return } // switched meanwhile
        teamNotes = notes
    }

    func teamNote(_ id: UUID) async throws -> TeamNoteDetail {
        guard let current else { throw WorkspaceError(status: 404, code: "not_found", message: "no workspace") }
        return try await service.note(current.id, note: id)
    }

    /// Signed out: nothing of the last account stays.
    func reset() {
        workspaces = []
        invitations = []
        members = []
        pendingInvites = []
        teamNotes = []
        WorkspaceDirectory.shared.setTeams([])
    }

    // MARK: Helpers

    private func apply(_ list: [Workspace]) {
        // Personal first, then teams; each in the order the server gave.
        workspaces = list.filter { !$0.isTeam } + list.filter(\.isTeam)
        WorkspaceDirectory.shared.setTeams(Set(teams.map(\.id)))
        if currentID == nil || !workspaces.contains(where: { $0.id == currentID }) {
            currentID = defaultPersonal?.id
            if let id = currentID { defaults.set(id.uuidString, forKey: Self.currentKey) }
        }
    }

    private func attempt(_ work: () async throws -> Void) async -> String? {
        do {
            try await work()
            return nil
        } catch let error as WorkspaceError {
            return error.userMessage
        } catch {
            return "Couldn't reach AgentPanda. Check your internet and try again."
        }
    }
}
