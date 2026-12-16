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

    private var displayName: String {
        let name = appState.profileName.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { return name }
        return account.session?.name ?? "Your account"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 9) {
                PandaMark(size: 28)
                Text("Panda").vlHeading(20, weight: .medium).foregroundStyle(Color.vlTextPrimary)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 14)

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
                .padding(.top, 18)
                .padding(.bottom, 4)
            SidebarButton(title: "Dictionary", icon: "character.book.closed", isSelected: false) {
                router.openNoteID = nil
                router.route = .settings(.voice(.focusWords))
            }
            SidebarButton(title: "AI Polish", icon: "sparkles", isSelected: false) {
                router.openNoteID = nil
                router.route = .settings(.voice(.aiPolish))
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
            .padding(.top, 18)
            .padding(.bottom, 4)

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

            SidebarProfileCard(name: displayName, openProfile: { router.route = .settings(.profile) },
                               openSettings: openSettings)
        }
        .padding(.horizontal, 10)
        .padding(.top, 46)
        .padding(.bottom, 14)
        .frame(width: 220)
        .frame(maxHeight: .infinity)
        .background(Color.vlSidebarBg)
        .overlay(alignment: .trailing) {
            // Up under the hidden titlebar too, like the sidebar's background.
            Rectangle().fill(Color.vlCardBorder).frame(width: 1).ignoresSafeArea()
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
            HStack(spacing: 10) {
                Button(action: openProfile) {
                    HStack(spacing: 10) {
                        PandaMark(size: 34)
                        Text(name).font(.vl(13.5, .semibold)).foregroundStyle(Color.vlTextPrimary)
                            .lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Settings")
                SidebarHelpMenu(openSettings: openSettings)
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
            Button("How Panda works") { open("https://www.vocallabs.ai/vocalflow") }
            Button("Email support") { open("mailto:support@vocallabs.ai") }
            Button("Contact us") { open("https://www.vocallabs.ai/contact") }
            Divider()
            Button("Settings…", action: openSettings)
        } label: {
            Image(systemName: "questionmark")
                .font(.vl(12, .medium))
                .foregroundStyle(Color.vlTextSecondary)
                .frame(width: 28, height: 28)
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

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let share = min(1, meter.usedToday(now: context.date) / UsageMeter.dailyLimit)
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
            .help("Speech-to-text used today on this Mac. The limit resets at midnight (India time).")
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
            .padding(.vertical, 7)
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
    /// Which page of the meetings list is showing (10 meetings a page).
    @State private var page = 0
    static let pageSize = 10

    private var folder: Folder? {
        if case .folder(let id) = router.route { return store.folders.first { $0.id == id } }
        return nil
    }

    private var paged: Paging.Page<Note> { Paging.page(visibleNotes, index: page, size: Self.pageSize) }

    private var visibleNotes: [Note] {
        let all = store.notes.sorted { $0.listDate > $1.listDate }
        guard let folder else { return all }
        return all.filter { $0.folderID == folder.id }
    }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                banners
                    .id("top")

                if folder == nil {
                    Text("Home")
                        .vlHeading(34)
                        .foregroundStyle(Color.vlTextPrimary)
                    HomeBanner(appState: appState)
                    QuickAccessRow(appState: appState, router: router)
                        .padding(.top, 10)
                        .padding(.bottom, 14)
                }

                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(folder?.name ?? "Your meetings")
                            .vlHeading(folder == nil ? 26 : 32)
                            .foregroundStyle(Color.vlTextPrimary)
                    }
                    Spacer()
                    Button {
                        Task {
                            let note = await store.createNote(folderID: folder?.id)
                            router.openNoteID = note.id
                        }
                    } label: {
                        Label("New note", systemImage: "square.and.pencil")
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

                if folder == nil && appState.showUpcomingMeetings {
                    ComingUpCard(calendar: calendar, store: store, recorder: recorder, router: router,
                                 startEventNotes: startEventNotes)
                }

                if store.isLoading && store.notes.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                } else if visibleNotes.isEmpty {
                    emptyState
                } else {
                    // Timeline: one card per day, one row per meeting (time | title + summary).
                    ForEach(groupedByDay, id: \.day) { group in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(Self.dayTitle(group.day).uppercased())
                                .font(.vlMono(11, .medium))
                                .kerning(1.2)
                                .foregroundStyle(Color.vlTextSecondary)
                                .padding(.leading, 2)
                            VStack(spacing: 0) {
                                ForEach(Array(group.notes.enumerated()), id: \.element.id) { index, note in
                                    if index > 0 {
                                        Rectangle().fill(Color.vlCardBorder).frame(height: 1)
                                    }
                                    TimelineRow(
                                        note: note,
                                        isRecording: recorder.activeNoteID == note.id,
                                        isEnhancing: recorder.enhancingNoteIDs.contains(note.id),
                                        folderName: folder == nil ? store.folders.first { $0.id == note.folderID }?.name : nil,
                                        folders: store.folders,
                                        onOpen: { router.openNoteID = note.id },
                                        onMove: { move(note, to: $0) },
                                        onDelete: { notePendingDelete = note }
                                    )
                                }
                            }
                            .background(Color.vlCardBg, in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.vlCardBorder, lineWidth: 1))
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                        }
                        .padding(.bottom, 8)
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
            Text("Click “Start meeting” when your call begins. Panda transcribes you and everyone else, then writes the notes.")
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

    static func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        let formatter = DateFormatter()
        formatter.dateFormat = "MMMM d, yyyy"
        return formatter.string(from: day)
    }
}

/// "Coming up": the next meetings from the Mac's calendar, with one-click notes.
private struct ComingUpCard: View {
    @ObservedObject var calendar: CalendarService
    @ObservedObject var store: NotesStore
    @ObservedObject var recorder: MeetingRecorder
    @ObservedObject var router: MainWindowRouter
    let startEventNotes: (UpcomingMeeting) -> Void

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "h:mma"
        f.amSymbol = "am"
        f.pmSymbol = "pm"
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("COMING UP")
                .font(.vlMono(11, .medium))
                .kerning(1.2)
                .foregroundStyle(Color.vlTextSecondary)
                .padding(.leading, 2)

            Group {
                if !calendar.isAuthorized {
                    HStack(spacing: 12) {
                        Image(systemName: "calendar").foregroundStyle(Color.vlAccentHover)
                        Text("Connect your calendar")
                            .font(.vl(13))
                            .foregroundStyle(Color.vlTextSecondary)
                        Spacer()
                        Button("Connect") { router.route = .settings(.calendar) }
                            .buttonStyle(VLSecondaryButtonStyle())
                    }
                    .padding(16)
                } else if calendar.upcoming.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "calendar.badge.checkmark").foregroundStyle(Color.vlTextSecondary)
                        Text("No upcoming meetings in the next \(CalendarService.lookaheadDays) days")
                            .font(.vl(13))
                            .foregroundStyle(Color.vlTextSecondary)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(calendar.upcoming.prefix(4).enumerated()), id: \.element.id) { index, meeting in
                            if index > 0 { Rectangle().fill(Color.vlCardBorder).frame(height: 1) }
                            row(meeting)
                        }
                    }
                }
            }
            .background(Color.vlCardBg, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.vlCardBorder, lineWidth: 1))
        }
    }

    private func row(_ meeting: UpcomingMeeting) -> some View {
        let existing = store.notes.first { $0.calendarEventID == meeting.id }
        let isLive = meeting.start <= Date() && meeting.end > Date()
        return HStack(spacing: 14) {
            VStack(spacing: 0) {
                Text(Self.dayLabel(meeting.start))
                    .font(.vl(10, .semibold))
                    .foregroundStyle(isLive ? Color.vlError : Color.vlTextSecondary)
                Text(Self.dayNumber(meeting.start))
                    .font(.vl(18, .semibold))
                    .foregroundStyle(Color.vlTextPrimary)
            }
            .frame(width: 40)

            RoundedRectangle(cornerRadius: 2)
                .fill(Color(cgColor: meeting.calendarColor ?? CGColor(gray: 0.5, alpha: 1)))
                .frame(width: 3, height: 34)

            VStack(alignment: .leading, spacing: 3) {
                Text(meeting.title)
                    .font(.vl(14, .semibold))
                    .foregroundStyle(Color.vlTextPrimary)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    Text("\(Self.timeFormatter.string(from: meeting.start)) – \(Self.timeFormatter.string(from: meeting.end))")
                    if meeting.attendeeCount > 0 { Label("\(meeting.attendeeCount)", systemImage: "person.2") }
                    if meeting.videoLink != nil { Label("Video call", systemImage: "video") }
                }
                .font(.vl(11.5))
                .foregroundStyle(Color.vlTextSecondary)
            }
            Spacer()
            if let link = meeting.videoLink {
                Button {
                    NSWorkspace.shared.open(link)
                } label: {
                    Image(systemName: "video")
                }
                .buttonStyle(VLSecondaryButtonStyle())
                .help("Join the call")
            }
            if let existing, recorder.activeNoteID != existing.id {
                Button("Open notes") { router.openNoteID = existing.id }
                    .buttonStyle(VLSecondaryButtonStyle())
            }
            if recorder.state == .idle {
                Button {
                    startEventNotes(meeting)
                } label: {
                    Label(existing == nil ? "Take notes" : "Resume", systemImage: "record.circle")
                }
                .buttonStyle(VLAccentButtonStyle())
            } else if recorder.activeNoteID == existing?.id {
                HStack(spacing: 5) { PulsingDot(); Text("Recording") }
                    .font(.vl(12))
                    .foregroundStyle(Color.vlError)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private static func dayLabel(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "TODAY" }
        if Calendar.current.isDateInTomorrow(date) { return "TMRW" }
        let f = DateFormatter()
        f.dateFormat = "EEE"
        return f.string(from: date).uppercased()
    }

    private static func dayNumber(_ date: Date) -> String {
        String(Calendar.current.component(.day, from: date))
    }
}

/// One meeting in the Home timeline: time on the left, title + summary on the
/// right, quick actions on hover.
private struct TimelineRow: View {
    let note: Note
    let isRecording: Bool
    let isEnhancing: Bool
    let folderName: String?
    let folders: [Folder]
    let onOpen: () -> Void
    let onMove: (UUID?) -> Void
    let onDelete: () -> Void
    @State private var hovering = false

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "h:mma"
        f.amSymbol = "am"
        f.pmSymbol = "pm"
        return f
    }()

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            Text(Self.timeFormatter.string(from: note.listDate))
                .font(.vl(12))
                .foregroundStyle(Color.vlTextSecondary)
                .frame(width: 64, alignment: .leading)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 5) {
                Text(note.displayTitle)
                    .font(.vl(14, .semibold))
                    .foregroundStyle(Color.vlTextPrimary)
                    .lineLimit(1)
                let summary = Self.summary(of: note)
                if !summary.isEmpty {
                    Text(summary)
                        .font(.vl(13))
                        .foregroundStyle(Color.vlTextPrimary.opacity(0.82))
                        .lineLimit(1)
                        .fixedSize(horizontal: false, vertical: true)
                }
                metaLine
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if hovering {
                HStack(spacing: 4) {
                    Button {
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        pasteboard.setString(note.enhancedNotes ?? note.userNotes, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.plain)
                    .help("Copy notes")

                    Menu {
                        Menu("Move to Folder") {
                            Button("None") { onMove(nil) }
                            ForEach(folders) { f in Button(f.name) { onMove(f.id) } }
                        }
                        Divider()
                        Button("Delete Note…", role: .destructive, action: onDelete)
                            .disabled(isRecording)
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(width: 22)
                }
                .font(.vl(13))
                .foregroundStyle(Color.vlTextSecondary)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(hovering ? Color.vlControlBg.opacity(0.55) : .clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: onOpen)
    }

    @ViewBuilder
    private var metaLine: some View {
        let duration: String? = {
            guard let start = note.startedAt, let end = note.endedAt, end > start else { return nil }
            return ElapsedText.format(end.timeIntervalSince(start))
        }()
        if isRecording || isEnhancing || duration != nil || folderName != nil {
            HStack(spacing: 10) {
                if isRecording {
                    HStack(spacing: 5) { PulsingDot(); Text("Recording") }
                        .foregroundStyle(Color.vlError)
                } else if isEnhancing {
                    Label("Writing notes…", systemImage: "sparkles")
                }
                if let duration { Label(duration, systemImage: "clock") }
                if let folderName { Label(folderName, systemImage: "folder") }
            }
            .font(.vl(11))
            .foregroundStyle(Color.vlTextSecondary)
        }
    }

    /// The enhancer's one-line summary (first plain line after the title), else
    /// the start of the user's own notes.
    static func summary(of note: Note) -> String {
        let source = note.hasEnhancedNotes ? (note.enhancedNotes ?? "") : note.userNotes
        let lines = source.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "-*• ")) }
            .map { $0.hasPrefix("[ ] ") || $0.hasPrefix("[x] ") ? String($0.dropFirst(4)) : $0 }
        return lines.prefix(note.hasEnhancedNotes ? 1 : 3).joined(separator: " ")
            .replacingOccurrences(of: "**", with: "")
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
