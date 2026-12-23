import SwiftUI

/// Root of the main window: sidebar (Home, folders, recording status) + content
/// (notes list, or the note editor when a note is open).
struct MainView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var store: NotesStore
    @ObservedObject var recorder: MeetingRecorder
    @ObservedObject var router: MainWindowRouter
    @ObservedObject var chat: NotesChatStore
    @ObservedObject var calendar: CalendarService
    let updater: UpdaterManager
    let notifier: MeetingNotifier?
    @ObservedObject var account: AccountManager
    /// Accessibility was granted during setup: start the hotkey.
    let onPermissionsReady: () -> Void
    /// Take notes for a calendar meeting ("Coming up").
    let startEventNotes: (UpcomingMeeting) -> Void

    var body: some View {
        Group {
            if showsOnboarding {
                // Welcome → sign in → (first run: key, permissions, practice) → the dashboard below.
                OnboardingFlow(appState: appState, account: account, onPermissionsReady: onPermissionsReady)
                    .transition(.opacity)
            } else if case .settings(let page) = router.route {
                // Settings replace the whole window content, sidebar included.
                AppSettingsView(appState: appState, updater: updater, store: store, calendar: calendar,
                                notifier: notifier, router: router, account: account, page: page)
            } else {
                HStack(spacing: 0) {
                    MainSidebar(appState: appState, account: account, store: store, recorder: recorder, router: router,
                                openSettings: { router.route = .settings(.preferences) })
                    Group {
                        if let noteID = router.openNoteID, store.note(id: noteID) != nil {
                            NoteDetailView(appState: appState, store: store, recorder: recorder,
                                           noteID: noteID, backTitle: backTitle, onBack: { router.openNoteID = nil })
                                .id(noteID)
                        } else if let teamNoteID = router.openTeamNoteID {
                            TeamNoteView(workspaces: .shared, noteID: teamNoteID, onBack: { router.openTeamNoteID = nil })
                                .id(teamNoteID)
                        } else {
                            switch router.route {
                            case .myNotes:
                                MyNotesPage(appState: appState, store: store, recorder: recorder,
                                            router: router, chat: chat)
                            case .chat:
                                ChatPage(appState: appState, chat: chat)
                            case .home, .folder, .settings:
                                NotesListPage(appState: appState, store: store, recorder: recorder,
                                              router: router, calendar: calendar,
                                              startEventNotes: startEventNotes)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(minWidth: 860, minHeight: 560)
        .onChange(of: account.isSignedIn) { signedIn in
            guard !signedIn else { return }
            WorkspaceStore.shared.reset()
            BillingStore.shared.signedOut()
        }
        // Text that sets no font of its own gets notype's Courier Prime, not the system font.
        .font(.vl(13))
        .background(Color.vlWindowBg)
        .tint(.vlAccent)
        .preferredColorScheme(.dark)
        .animation(.easeInOut(duration: 0.45), value: showsOnboarding)
        .onChange(of: showsOnboarding) { onboarding in
            // Arriving at the dashboard lands on its home, whatever was open before signing out.
            guard !onboarding else { return }
            router.openNoteID = nil
            router.route = .home
        }
        .task {
            // AppDelegate already connects at launch; only retry if that never ran.
            if !store.hasLoadedOnce && !store.isLoading { await store.refresh() }
        }
    }

    /// The dashboard needs a signed-in, set-up account.
    private var showsOnboarding: Bool { !account.isSignedIn || !appState.onboardingCompleted }

    /// Label for the note editor's back button: where "back" goes.
    private var backTitle: String {
        switch router.route {
        case .home:              return "Home"
        case .myNotes:           return "My notes"
        case .chat:              return "Chat"
        case .folder(let id):    return store.folders.first { $0.id == id }?.name ?? "Back"
        case .settings:          return "Back"
        }
    }
}

// MARK: - Sidebar

private struct MainSidebar: View {
    @ObservedObject var appState: AppState
    @ObservedObject var account: AccountManager
    @ObservedObject var store: NotesStore
    @ObservedObject var recorder: MeetingRecorder
    @ObservedObject var router: MainWindowRouter
    let openSettings: () -> Void

    @State private var isAddingFolder = false
    @State private var newFolderName = ""
    @State private var folderPendingDelete: Folder?
    @ObservedObject private var workspaces = WorkspaceStore.shared
    @State private var creatingWorkspace = false

    private var displayName: String {
        let name = appState.profileName.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { return name }
        return account.session?.name ?? "Your account"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 9) {
                AgentPandaMark(size: 28)
                // The logo in notype's serif, as on the landing page.
                Text("AgentPanda").font(NotypeFont.serif(24)).tracking(-0.48).foregroundStyle(Color.vlTextPrimary)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, workspaces.current == nil ? 18 : 12)

            // JetMail's switcher: which workspace's notes the window shows.
            WorkspaceSwitcher(workspaces: workspaces,
                              create: { creatingWorkspace = true },
                              openSettings: { router.route = .settings(.workspace) })
                .padding(.bottom, workspaces.current == nil ? 0 : 14)

            SidebarButton(title: "Home", icon: "house",
                          isSelected: router.route == .home && router.openNoteID == nil) {
                router.route = .home
                router.openNoteID = nil
            }
            SidebarButton(title: "Chat", icon: "bubble.left",
                          isSelected: router.route == .chat && router.openNoteID == nil) {
                router.route = .chat
                router.openNoteID = nil
            }

            Text("Your space").font(.vl(11, .semibold)).foregroundStyle(Color.vlTextSecondary)
                .padding(.horizontal, 10)
                .padding(.top, 20)
                .padding(.bottom, 6)
            SidebarButton(title: "Dictionary", icon: "character.book.closed", isSelected: false) {
                router.openNoteID = nil
                router.route = .settings(.voice(.focusWords))
            }
            SidebarButton(title: "AI Polish", icon: "sparkles", isSelected: false) {
                router.openNoteID = nil
                router.route = .settings(.voice(.aiPolish))
            }
            SidebarButton(title: "Billing", icon: "creditcard", isSelected: false) {
                router.openNoteID = nil
                router.route = .settings(.billing)
            }

            HStack {
                Text("Spaces").font(.vl(11, .semibold)).foregroundStyle(Color.vlTextSecondary)
                Spacer()
                Button {
                    isAddingFolder = true
                } label: {
                    Image(systemName: "plus").font(.vl(11, .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.vlTextSecondary)
                .help("New folder")
            }
            .padding(.horizontal, 10)
            .padding(.top, 20)
            .padding(.bottom, 6)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    SidebarButton(title: "My notes", icon: "lock.fill",
                                  isSelected: router.route == .myNotes && router.openNoteID == nil) {
                        router.route = .myNotes
                        router.openNoteID = nil
                    }
                    ForEach(store.folders) { folder in
                        SidebarButton(title: folder.name, icon: "folder",
                                      isSelected: router.route == .folder(folder.id) && router.openNoteID == nil) {
                            router.route = .folder(folder.id)
                            router.openNoteID = nil
                        }
                        .contextMenu {
                            Button("Delete Folder…", role: .destructive) { folderPendingDelete = folder }
                        }
                    }
                    if isAddingFolder {
                        TextField("Folder name", text: $newFolderName)
                            .textFieldStyle(.plain)
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .vlControlSurface()
                            .onSubmit(commitFolder)
                            .onExitCommand { isAddingFolder = false; newFolderName = "" }
                    }
                }
            }

            Spacer(minLength: 8)

            if recorder.state != .idle {
                RecordingStatusCard(recorder: recorder, store: store, router: router)
                    .padding(.bottom, 8)
            }

            WorkspaceInviteBanner(workspaces: workspaces)
                .padding(.bottom, workspaces.invitations.isEmpty ? 0 : 8)

            SidebarProfileCard(name: displayName, openProfile: { router.route = .settings(.profile) },
                               openSettings: openSettings)
        }
        .padding(.horizontal, 10)
        .padding(.top, 46)
        .padding(.bottom, 14)
        .frame(width: 232)
        .frame(maxHeight: .infinity)
        .background(Color.vlSidebarBg)
        .overlay(alignment: .trailing) {
            // Up under the hidden titlebar too, like the sidebar's background.
            Rectangle().fill(Color.vlCardBorder).frame(width: 1).ignoresSafeArea()
        }
        .task { await workspaces.refresh(name: displayName) }
        .sheet(isPresented: $creatingWorkspace) {
            CreateWorkspaceSheet(workspaces: workspaces) { creatingWorkspace = false }
        }
        .alert("Delete folder “\(folderPendingDelete?.name ?? "")”?",
               isPresented: Binding(get: { folderPendingDelete != nil },
                                    set: { if !$0 { folderPendingDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let folder = folderPendingDelete {
                    if router.route == .folder(folder.id) { router.route = .home }
                    Task { await store.deleteFolder(id: folder.id) }
                }
                folderPendingDelete = nil
            }
            Button("Cancel", role: .cancel) { folderPendingDelete = nil }
        } message: {
            Text("Notes in this folder are kept and move back to Home.")
        }
    }

    private func commitFolder() {
        let name = newFolderName
        isAddingFolder = false
        newFolderName = ""
        Task { await store.createFolder(name: name) }
    }
}

/// Bottom of the sidebar, a card in the style of Kivi's (the user's pick): the panda, who's
/// signed in (click for Settings → Profile), help, and today's speech-to-text against the server's
/// daily cap (`UsageMeter`).
struct SidebarProfileCard: View {
    let name: String
    let openProfile: () -> Void
    let openSettings: () -> Void
    var meter: UsageMeter = .shared

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 6) {
                Button(action: openProfile) {
                    HStack(spacing: 7) {
                        AgentPandaMark(size: 28, animated: false)
                        // Courier Prime is wide: shrink a long name a little before cutting it.
                        Text(name).font(.vl(12.5, .semibold)).foregroundStyle(Color.vlTextPrimary)
                            .lineLimit(1).minimumScaleFactor(0.7).truncationMode(.tail)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Settings")
                SidebarHelpMenu(openSettings: openSettings)
                Button(action: openSettings) {
                    Image(systemName: "gearshape")
                        .font(.vl(11, .medium))
                        .foregroundStyle(Color.vlTextSecondary)
                        .frame(width: 24, height: 24)
                        .overlay(Circle().stroke(Color.vlControlBorder, lineWidth: 1))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Settings")
            }
            UsageMeterBar(meter: meter)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.vlControlBg))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.vlCardBorder, lineWidth: 1))
    }
}

/// The sidebar card's "?": how Panda works, support and contact (vocallabs.ai), and Settings.
private struct SidebarHelpMenu: View {
    let openSettings: () -> Void

    var body: some View {
        Menu {
            Button("How AgentPanda works") { open("https://www.vocallabs.ai/vocalflow") }
            Button("Email support") { open("mailto:support@vocallabs.ai") }
            Button("Contact us") { open("https://www.vocallabs.ai/contact") }
            Divider()
            Button("Settings…", action: openSettings)
        } label: {
            Image(systemName: "questionmark")
                .font(.vl(11, .medium))
                .foregroundStyle(Color.vlTextSecondary)
                .frame(width: 24, height: 24)
                .overlay(Circle().stroke(Color.vlControlBorder, lineWidth: 1))
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Help")
    }

    private func open(_ link: String) {
        if let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }
}

/// A thin bar of today's speech-to-text against the server's daily cap, and "1h 20m of 12h today".
/// Ticks every 30 s so a running meeting moves it.
private struct UsageMeterBar: View {
    @ObservedObject var meter: UsageMeter
    @ObservedObject private var billing = BillingStore.shared

    var body: some View {
        if meter.limit == nil {
            // Enterprise: no daily cap.
            HStack(spacing: 6) {
                Circle().fill(Color.vlAccent).frame(width: 6, height: 6)
                Text("\(billing.tier.name) · no daily limit")
                    .font(.vl(11.5)).foregroundStyle(Color.vlTextSecondary)
                    .lineLimit(1)
            }
            .task { await billing.refresh() }
        } else {
            limitBar.task { await billing.refresh() }
        }
    }

    private var limitBar: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let share = min(1, meter.usedToday(now: context.date) / (meter.limit ?? UsageMeter.dailyLimit))
            VStack(alignment: .leading, spacing: 7) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.vlCardBorder)
                        Capsule().fill(share >= 1 ? Color.vlError : Color.vlAccent)
                            .frame(width: share > 0 ? max(4, geo.size.width * share) : 0)
                    }
                }
                .frame(height: 5)
                Text(meter.summary(now: context.date))
                    .font(.vl(11.5)).foregroundStyle(Color.vlTextSecondary)
                    .lineLimit(1)
            }
            .help("Speech-to-text used today on this Mac, against your plan's daily limit (one for your account, in every workspace). It resets at midnight (India time).")
        }
    }
}

private struct SidebarButton: View {
    let title: String
    let icon: String
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon).font(.vl(12)).frame(width: 16)
                Text(title).font(.vl(13)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(isSelected ? Color.vlTextPrimary : Color.vlTextSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isSelected ? Color.vlControlBg : (hovering ? Color.vlControlBg.opacity(0.5) : .clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Live "Recording · 12:03 · Stop" card pinned to the bottom of the sidebar.
private struct RecordingStatusCard: View {
    @ObservedObject var recorder: MeetingRecorder
    @ObservedObject var store: NotesStore
    @ObservedObject var router: MainWindowRouter

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                PulsingDot()
                Text(recorder.state == .stopping ? "Finishing…" : "Recording")
                    .font(.vl(12, .semibold))
                    .foregroundStyle(Color.vlTextPrimary)
                Spacer()
                ElapsedText(since: recorder.recordingStartedAt)
            }
            if let id = recorder.activeNoteID, let note = store.note(id: id) {
                Button(note.displayTitle) { router.openNoteID = id }
                    .buttonStyle(.plain)
                    .font(.vl(11))
                    .foregroundStyle(Color.vlTextSecondary)
                    .lineLimit(1)
            }
            if recorder.state == .recording {
                Button {
                    Task { await recorder.stop() }
                } label: {
                    Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(VLSecondaryButtonStyle())
            }
        }
        .padding(10)
        .background(Color.vlCardBg, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.vlError.opacity(0.5), lineWidth: 1))
    }
}

struct PulsingDot: View {
    @State private var on = false
    var body: some View {
        Circle()
            .fill(Color.vlError)
            .frame(width: 8, height: 8)
            .opacity(on ? 1 : 0.35)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { on = true }
            }
    }
}

struct ElapsedText: View {
    let since: Date?
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(Self.format(since.map { context.date.timeIntervalSince($0) } ?? 0))
                .font(.vlMono(12))
                .foregroundStyle(Color.vlTextSecondary)
        }
    }

    static func format(_ interval: TimeInterval) -> String {
        NoteEnhancer.timestamp(ms: Int(interval * 1000))
    }
}

// MARK: - Notes list (Home / folder)

private struct NotesListPage: View {
    @ObservedObject var appState: AppState
    @ObservedObject var store: NotesStore
    @ObservedObject var recorder: MeetingRecorder
    @ObservedObject var router: MainWindowRouter
    @ObservedObject var calendar: CalendarService
    let startEventNotes: (UpcomingMeeting) -> Void

    @State private var notePendingDelete: Note?
    /// Which page of the meetings list is showing. 8 a page, so a page and "Coming up" fit in the
    /// window without scrolling (the user asked, 2026-12-19).
    @State private var page = 0
    static let pageSize = 8

    private var folder: Folder? {
        if case .folder(let id) = router.route { return store.folders.first { $0.id == id } }
        return nil
    }

    private var paged: Paging.Page<Note> { Paging.page(visibleNotes, index: page, size: Self.pageSize) }

    @ObservedObject private var workspaces = WorkspaceStore.shared

    private var visibleNotes: [Note] {
        let mine = store.notes.filter { workspaces.contains($0) }
        guard let folder else {
            return (mine + teammatesNotes(excluding: mine)).sorted { $0.listDate > $1.listDate }
        }
        return mine.filter { $0.folderID == folder.id }.sorted { $0.listDate > $1.listDate }
    }

    /// A team workspace's notes from teammates (yours are on this Mac already), as rows to list.
    private func teammatesNotes(excluding mine: [Note]) -> [Note] {
        let local = Set(mine.map(\.id))
        return workspaces.teamNotes.filter { !$0.isMine && !local.contains($0.id) }.map { remote in
            let started = remote.startedAt ?? Date.distantPast
            return Note(id: remote.id, folderID: nil, title: remote.title, userNotes: "", enhancedNotes: nil,
                        calendarEventID: nil, startedAt: remote.startedAt, endedAt: remote.endedAt,
                        createdAt: started, updatedAt: started, workspaceID: workspaces.current?.id)
        }
    }

    private var teammateNoteIDs: Set<UUID> {
        Set(workspaces.teamNotes.filter { !$0.isMine }.map(\.id))
    }

    private func owner(of note: Note) -> String? {
        guard teammateNoteIDs.contains(note.id) else { return nil }
        let name = workspaces.teamNotes.first { $0.id == note.id }?.ownerName ?? ""
        return name.isEmpty ? "A teammate" : name
    }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                banners
                    .id("top")

                // Granola's layout. On Home the actions sit on "Coming up"'s heading line, so the
                // card and the first meetings fit without scrolling; elsewhere they get their own row.
                if folder == nil && appState.showUpcomingMeetings {
                    ComingUpCard(calendar: calendar, store: store, recorder: recorder, router: router,
                                 startEventNotes: startEventNotes, accessory: AnyView(actions))
                        .padding(.bottom, 4)
                } else {
                    HStack(alignment: .center, spacing: 8) {
                        if let folder {
                            Text(folder.name).vlHeading(VLPage.titleSize).foregroundStyle(Color.vlTextPrimary)
                        }
                        Spacer()
                        actions
                    }
                }

                if store.isLoading && store.notes.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                } else if visibleNotes.isEmpty {
                    emptyState
                } else {
                    ForEach(groupedByDay, id: \.day) { group in
                        VStack(alignment: .leading, spacing: 0) {
                            Text(ComingUp.dayTitle(group.day))
                                .font(.vl(13, .medium))
                                .foregroundStyle(Color.vlTextSecondary)
                                .padding(.leading, 10)
                                .padding(.bottom, 6)
                            ForEach(group.notes) { note in
                                NoteRow(
                                    note: note,
                                    isRecording: recorder.activeNoteID == note.id,
                                    isEnhancing: recorder.enhancingNoteIDs.contains(note.id),
                                    folderName: folder == nil ? store.folders.first { $0.id == note.folderID }?.name : nil,
                                    folders: store.folders,
                                    onOpen: {
                                        if teammateNoteIDs.contains(note.id) {
                                            router.openNoteID = nil
                                            router.openTeamNoteID = note.id
                                        } else {
                                            router.openNoteID = note.id
                                        }
                                    },
                                    onMove: { move(note, to: $0) },
                                    onDelete: { notePendingDelete = note },
                                    owner: owner(of: note)
                                )
                            }
                        }
                        .padding(.bottom, 6)
                    }
                    if paged.count > 1 {
                        pager(proxy)
                    }
                }
            }
            .padding(.horizontal, VLPage.horizontal)
            .padding(.top, VLPage.top)
            .padding(.bottom, VLPage.bottom)
            .frame(maxWidth: VLPage.width)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: router.route) { _ in page = 0 }
        }
        .alert("Delete “\(notePendingDelete?.displayTitle ?? "")”?",
               isPresented: Binding(get: { notePendingDelete != nil },
                                    set: { if !$0 { notePendingDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let note = notePendingDelete { Task { await store.deleteNote(id: note.id) } }
                notePendingDelete = nil
            }
            Button("Cancel", role: .cancel) { notePendingDelete = nil }
        } message: {
            Text("The notes and transcript are deleted permanently.")
        }
    }

    @ViewBuilder
    private var banners: some View {
        if let error = store.lastError {
            Banner(icon: "exclamationmark.triangle.fill", tint: .vlError, text: error,
                   actionTitle: "Dismiss", action: { store.lastError = nil })
        }
        if let error = recorder.lastError {
            Banner(icon: "exclamationmark.triangle.fill", tint: .vlError, text: error,
                   actionTitle: "Dismiss", action: { recorder.lastError = nil })
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "waveform.and.mic")
                .font(.vl(34))
                .foregroundStyle(Color.vlAccentHover)
            Text(folder == nil ? "No notes yet" : "This folder is empty")
                .font(.vl(16, .semibold))
                .foregroundStyle(Color.vlTextPrimary)
            Text("Click “Start meeting” when your call begins. AgentPanda transcribes you and everyone else, then writes the notes.")
                .font(.vl(13))
                .foregroundStyle(Color.vlTextSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }

    private func move(_ note: Note, to folderID: UUID?) {
        var n = note
        n.folderID = folderID
        Task { await store.saveNow(n) }
    }

    /// Previous / "Page 2 of 5" / Next, under the list.
    private func pager(_ proxy: ScrollViewProxy) -> some View {
        let current = paged
        return HStack(spacing: 12) {
            Button {
                page = current.index - 1
                withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo("top", anchor: .top) }
            } label: {
                Label("Previous", systemImage: "chevron.left")
            }
            .buttonStyle(VLSecondaryButtonStyle())
            .disabled(current.index == 0)
            Spacer()
            Text("Page \(current.index + 1) of \(current.count) · \(visibleNotes.count) meetings")
                .vlLabel(11)
                .foregroundStyle(Color.vlTextSecondary)
            Spacer()
            Button {
                page = current.index + 1
                withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo("top", anchor: .top) }
            } label: {
                HStack(spacing: 6) {
                    Text("Next")
                    Image(systemName: "chevron.right")
                }
            }
            .buttonStyle(VLSecondaryButtonStyle())
            .disabled(current.index >= current.count - 1)
        }
        .padding(.top, 4)
    }

    /// New note / Start meeting.
    private var actions: some View {
        HStack(spacing: 8) {
            Button {
                Task {
                    let note = await store.createNote(folderID: folder?.id)
                    router.openNoteID = note.id
                }
            } label: {
                Label("New note", systemImage: "plus")
            }
            .buttonStyle(VLSecondaryButtonStyle())

            Button {
                Task {
                    let note = await store.createNote(folderID: folder?.id)
                    router.openNoteID = note.id
                    await recorder.start(noteID: note.id)
                }
            } label: {
                Label("Start meeting", systemImage: "record.circle")
            }
            .buttonStyle(VLAccentButtonStyle())
            .disabled(recorder.state != .idle)
        }
    }

    private var groupedByDay: [(day: Date, notes: [Note])] {
        let calendar = Calendar.current
        var order: [Date] = []
        var groups: [Date: [Note]] = [:]
        for note in paged.items {
            let day = calendar.startOfDay(for: note.listDate)
            if groups[day] == nil { order.append(day) }
            groups[day, default: []].append(note)
        }
        return order.map { ($0, groups[$0] ?? []) }
    }
}

struct Banner: View {
    let icon: String
    let tint: Color
    let text: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text)
                .font(.vl(12))
                .foregroundStyle(Color.vlTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(VLSecondaryButtonStyle())
            }
        }
        .padding(12)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(tint.opacity(0.35), lineWidth: 1))
    }
}

/// Splits a list into pages. Pure, so it's tested (`PagingTests`).
enum Paging {
    struct Page<Item> {
        let items: [Item]
        /// The page shown, clamped to the pages there are (0-based).
        let index: Int
        /// How many pages there are (at least 1).
        let count: Int
    }

    static func page<Item>(_ items: [Item], index: Int, size: Int) -> Page<Item> {
        let size = max(1, size)
        let count = max(1, (items.count + size - 1) / size)
        let index = min(max(0, index), count - 1)
        let start = index * size
        let end = min(items.count, start + size)
        return Page(items: start < end ? Array(items[start..<end]) : [], index: index, count: count)
    }
}
