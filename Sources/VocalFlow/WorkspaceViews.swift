import SwiftUI

// The workspace pieces of the main window (Workspaces.swift has the data): the switcher at the
// top of the sidebar (JetMail's), the sheet that makes a workspace, the banner for an invitation
// to someone's team, and the read-only page of a teammate's meeting notes.

// MARK: - Switcher

/// The open workspace's tile and name; its menu lists personal workspaces, then teams, then
/// "New workspace" and the workspace's settings.
struct WorkspaceSwitcher: View {
    @ObservedObject var workspaces: WorkspaceStore
    let create: () -> Void
    let openSettings: () -> Void

    var body: some View {
        if let current = workspaces.current {
            Menu {
                if !workspaces.personal.isEmpty {
                    Section("Personal") {
                        ForEach(workspaces.personal) { item($0) }
                    }
                }
                if !workspaces.teams.isEmpty {
                    Section("Teams") {
                        ForEach(workspaces.teams) { item($0) }
                    }
                }
                Divider()
                Button("New workspace…", action: create)
                Button("Workspace settings", action: openSettings)
            } label: {
                HStack(spacing: 9) {
                    WorkspaceTile(workspace: current, size: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(current.name)
                            .font(.vl(12.5, .semibold))
                            .foregroundStyle(Color.vlTextPrimary)
                            .lineLimit(1)
                        Text(current.isTeam ? "Team · \(current.members) \(current.members == 1 ? "member" : "members")" : "Just you")
                            .font(.vl(11))
                            .foregroundStyle(Color.vlTextSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.vl(9, .bold))
                        .foregroundStyle(Color.vlTextSecondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.vlControlBg))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.vlCardBorder, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
        }
    }

    @ViewBuilder
    private func item(_ workspace: Workspace) -> some View {
        Button {
            workspaces.select(workspace.id)
        } label: {
            if workspace.id == workspaces.current?.id {
                Label(workspace.name, systemImage: "checkmark")
            } else {
                Text(workspace.name)
            }
        }
    }
}

/// A workspace's letter on a tile: green for a team, stone for personal.
struct WorkspaceTile: View {
    let workspace: Workspace
    var size: CGFloat = 26

    var body: some View {
        Text(workspace.initial)
            .font(.vl(size * 0.46, .bold))
            .foregroundStyle(workspace.isTeam ? Color.vlOnAccent : Color.vlTextPrimary)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(workspace.isTeam ? Color.vlAccent : Color.vlCardBorder))
    }
}

// MARK: - New workspace

/// Name and kind: personal (just you) or team (invite people).
struct CreateWorkspaceSheet: View {
    @ObservedObject var workspaces: WorkspaceStore
    var startAsTeam = false
    let close: () -> Void
    @ObservedObject private var billing = BillingStore.shared
    @State private var name = ""
    @State private var kind = "personal"
    @State private var busy = false
    @State private var error: String?

    /// Teams come with Enterprise (the server refuses them on other plans too).
    private var canMakeTeam: Bool { billing.tier == .enterprise }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("New workspace").vlHeading(24).foregroundStyle(Color.vlTextPrimary)
            HStack(spacing: 10) {
                kindCard("team", icon: "person.2", title: "Team",
                         line: canMakeTeam ? "Invite people" : "With Enterprise", enabled: canMakeTeam)
                kindCard("personal", icon: "person", title: "Personal", line: "Just you")
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Name").font(.vl(12)).foregroundStyle(Color.vlTextSecondary)
                TextField(kind == "team" ? "Acme sales" : "Side project", text: $name)
                    .textFieldStyle(.plain)
                    .font(.vl(13))
                    .foregroundStyle(Color.vlTextPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.vlControlBg, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.vlControlBorder, lineWidth: 1))
                    .onSubmit(create)
            }
            HStack(spacing: 10) {
                if let error { Text(error).font(.vl(12)).foregroundStyle(Color.vlError).lineLimit(2) }
                Spacer(minLength: 8)
                Button("Cancel", action: close).buttonStyle(VLSecondaryButtonStyle())
                Button(busy ? "Creating…" : "Create", action: create)
                    .buttonStyle(VLAccentButtonStyle())
                    .disabled(trimmed.isEmpty || busy)
            }
        }
        .padding(28)
        .frame(width: 440)
        .background(Color.vlWindowBg)
        .onAppear { kind = canMakeTeam && (startAsTeam || kind == "team") ? "team" : "personal" }
        .onChange(of: canMakeTeam) { can in if !can { kind = "personal" } }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func create() {
        guard !trimmed.isEmpty, !busy else { return }
        busy = true
        error = nil
        Task {
            let problem = await workspaces.create(name: String(trimmed.prefix(80)), kind: kind)
            busy = false
            if let problem { error = problem } else { close() }
        }
    }

    private func kindCard(_ value: String, icon: String, title: String, line: String,
                          enabled: Bool = true) -> some View {
        let selected = kind == value
        return Button {
            kind = value
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: icon).font(.vl(15)).foregroundStyle(selected ? Color.vlAccent : Color.vlTextSecondary)
                Text(title).font(.vl(13.5, .bold)).foregroundStyle(Color.vlTextPrimary)
                Text(line).font(.vl(11.5)).foregroundStyle(Color.vlTextSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 12).fill(selected ? Color.vlAccent.opacity(0.08) : Color.vlCardBg))
            .overlay(RoundedRectangle(cornerRadius: 12)
                .stroke(selected ? Color.vlAccent.opacity(0.8) : Color.vlCardBorder, lineWidth: selected ? 1.5 : 1))
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.5)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

// MARK: - Invitations

/// "Riya invited you to Acme sales" with Join / Decline (the first waiting invitation).
struct WorkspaceInviteBanner: View {
    @ObservedObject var workspaces: WorkspaceStore
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        if let invite = workspaces.invitations.first {
            VStack(alignment: .leading, spacing: 8) {
                Text(line(invite))
                    .font(.vl(11.5))
                    .foregroundStyle(Color.vlTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let error {
                    Text(error).font(.vl(11)).foregroundStyle(Color.vlError)
                }
                HStack(spacing: 6) {
                    Button(busy ? "Joining…" : "Join") { answer(invite, join: true) }
                        .buttonStyle(VLAccentButtonStyle())
                    Button("Decline") { answer(invite, join: false) }
                        .buttonStyle(VLSecondaryButtonStyle())
                }
                .disabled(busy)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.vlAccent.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.vlAccent.opacity(0.5), lineWidth: 1))
        }
    }

    private func line(_ invite: WorkspaceInvite) -> String {
        let who = invite.invitedByName?.trimmingCharacters(in: .whitespaces)
        if let who, !who.isEmpty { return "\(who) invited you to \(invite.workspaceName)" }
        return "You're invited to \(invite.workspaceName)"
    }

    private func answer(_ invite: WorkspaceInvite, join: Bool) {
        busy = true
        error = nil
        Task {
            let problem = join ? await workspaces.accept(invite) : await workspaces.decline(invite)
            busy = false
            error = problem
        }
    }
}

// MARK: - A teammate's note

/// A teammate's meeting, read-only: its AI notes and transcript from the team's account copy.
struct TeamNoteView: View {
    @ObservedObject var workspaces: WorkspaceStore
    let noteID: UUID
    let onBack: () -> Void
    @State private var note: TeamNoteDetail?
    @State private var failed = false
    @State private var showTranscript = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Button(action: onBack) {
                    Label(workspaces.current?.name ?? "Home", systemImage: "chevron.left").font(.vl(12))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.vlTextSecondary)

                if let note {
                    Text(note.title.isEmpty ? Note.untitled : note.title)
                        .font(.vl(30))
                        .foregroundStyle(Color.vlTextPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Label(note.ownerName ?? "A teammate", systemImage: "person.crop.circle")
                        if let started = note.startedAt {
                            Text("·")
                            Text(BillingFormat.day(started) + " " + started.clockTime)
                        }
                    }
                    .font(.vl(12))
                    .foregroundStyle(Color.vlTextSecondary)

                    HStack(spacing: 4) {
                        tab("Notes", selected: !showTranscript) { showTranscript = false }
                        tab("Transcript", selected: showTranscript) { showTranscript = true }
                    }
                    .padding(3)
                    .background(Color.vlSidebarBg, in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.vlCardBorder, lineWidth: 1))
                    .padding(.bottom, 6)

                    if showTranscript {
                        transcript(note)
                    } else if let body = note.bodyMd, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        MarkdownView(markdown: body)
                    } else {
                        Text("No notes yet.").font(.vl(13)).foregroundStyle(Color.vlTextSecondary)
                    }
                } else if failed {
                    Text("Couldn't open this note.").font(.vl(13)).foregroundStyle(Color.vlTextSecondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.horizontal, VLPage.horizontal)
            .padding(.top, VLPage.top)
            .padding(.bottom, VLPage.bottom)
            .frame(maxWidth: VLPage.readingWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .task(id: noteID) {
            do {
                note = try await workspaces.teamNote(noteID)
            } catch {
                failed = true
            }
        }
    }

    private func tab(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.vl(12, .medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .foregroundStyle(selected ? Color.vlTextPrimary : Color.vlTextSecondary)
                .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color.vlControlBg : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func transcript(_ note: TeamNoteDetail) -> some View {
        let turns = note.transcript?.turns ?? []
        if turns.isEmpty {
            Text("No transcript.").font(.vl(13)).foregroundStyle(Color.vlTextSecondary)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(turns.enumerated()), id: \.offset) { _, turn in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(turn.speaker ?? "Speaker").font(.vl(12, .bold)).foregroundStyle(Color.vlAccent)
                            if let at = turn.at { Text(at).font(.vl(11)).foregroundStyle(Color.vlTextSecondary) }
                        }
                        Text(turn.text)
                            .font(.vl(13))
                            .foregroundStyle(Color.vlTextPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Color.vlControlBg))
                    }
                }
                if note.transcript?.truncated == true {
                    Text("The rest of this transcript is on its owner's Mac.")
                        .font(.vl(11.5)).foregroundStyle(Color.vlTextSecondary)
                }
            }
        }
    }
}
