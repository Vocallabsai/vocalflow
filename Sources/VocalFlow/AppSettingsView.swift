import AppKit
import EventKit
import ServiceManagement
import SwiftUI
import UserNotifications

/// Pages of the in-window settings.
enum AppSettingsPage: Hashable {
    case preferences
    case profile
    case calendar
    case notifications
    /// The dictation ("voice typing") pages, rendered by the existing SettingsView.
    case voice(SettingsSection)
}

/// Settings inside the main window: its own sidebar (profile header + pages) and
/// a page of grouped cards — the same window, never a separate one.
struct AppSettingsView: View {
    @ObservedObject var appState: AppState
    let updater: UpdaterManager
    @ObservedObject var store: NotesStore
    @ObservedObject var calendar: CalendarService
    let notifier: MeetingNotifier?
    @ObservedObject var router: MainWindowRouter
    @ObservedObject var account: AccountManager
    let page: AppSettingsPage
    @State private var confirmLogout = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Group {
                switch page {
                case .preferences:   PreferencesPage(appState: appState, recorderSupportsSystemAudio: systemAudioSupported)
                case .profile:       ProfilePage(appState: appState, store: store, account: account)
                case .calendar:      CalendarSettingsPage(appState: appState, calendar: calendar)
                case .notifications: NotificationsSettingsPage(appState: appState, notifier: notifier)
                case .voice(let section):
                    SettingsView(appState: appState, updater: updater, embeddedSection: section)
                        .id(section)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var systemAudioSupported: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                router.route = .home
            } label: {
                Label("Back to notes", systemImage: "chevron.left")
                    .font(.vl(12))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.vlTextSecondary)
            .padding(.horizontal, 10)
            .padding(.bottom, 14)

            profileHeader.padding(.bottom, 16)

            item("Preferences", "slider.horizontal.3", .preferences)
            item("Profile", "person", .profile)
            item("Calendar", "calendar", .calendar)
            item("Notifications", "bell", .notifications)

            sectionLabel("Voice typing")
            item("Dictation", "waveform", .voice(.dictation))
            item("Transcription", "text.bubble", .voice(.transcription))
            item("AI Polish", "sparkles", .voice(.aiPolish))
            item("Corrections", "checkmark.seal", .voice(.corrections))
            item("Dictionary", "character.book.closed", .voice(.focusWords))

            sectionLabel("App")
            item("Permissions", "lock.shield", .voice(.permissions))
            item("About", "info.circle", .voice(.about))

            Spacer(minLength: 8)

            if account.isSignedIn {
                Button { confirmLogout = true } label: {
                    HStack(spacing: 9) {
                        Image(systemName: "rectangle.portrait.and.arrow.right").font(.vl(12)).frame(width: 16)
                        Text("Log out").font(.vl(13))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(Color.vlError)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .overlay(alignment: .top) { Rectangle().fill(Color.vlCardBorder).frame(height: 1).offset(y: -6) }
            }
        }
        .logoutConfirmation(isPresented: $confirmLogout, account: account)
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
    }

    private var profileHeader: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().fill(LinearGradient.vlAccent)
                Text(initials)
                    .font(.vl(18, .semibold))
                    .foregroundStyle(Color.vlOnAccent)
            }
            .frame(width: 48, height: 48)
            Text(appState.profileName.isEmpty ? "Your profile" : appState.profileName)
                .font(.vl(14, .semibold))
                .foregroundStyle(Color.vlTextPrimary)
                .lineLimit(1)
            Text(profileSubtitle)
                .font(.vl(11))
                .foregroundStyle(Color.vlTextSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { router.route = .settings(.profile) }
    }

    private var initials: String {
        let parts = appState.profileName.split(separator: " ").prefix(2)
        let letters = parts.compactMap(\.first).map { String($0).uppercased() }.joined()
        return letters.isEmpty ? "Z" : letters
    }

    private var profileSubtitle: String {
        let role = [appState.profileJobTitle, appState.profileCompany]
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return role.isEmpty ? "Add your name and company" : role.joined(separator: " · ")
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.vl(11, .semibold))
            .foregroundStyle(Color.vlTextSecondary)
            .padding(.horizontal, 10)
            .padding(.top, 16)
            .padding(.bottom, 4)
    }

    private func item(_ title: String, _ icon: String, _ target: AppSettingsPage) -> some View {
        let selected = page == target
        return Button {
            router.route = .settings(target)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: icon).font(.vl(12)).frame(width: 16)
                Text(title).font(.vl(13))
                Spacer(minLength: 0)
            }
            .foregroundStyle(selected ? Color.vlTextPrimary : Color.vlTextSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.vlControlBg : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Building blocks

/// Page scaffold: large title + optional subtitle, centered column.
private struct SettingsPageScaffold<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                        .vlHeading(VLPage.titleSize)
                        .foregroundStyle(Color.vlTextPrimary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.vl(13))
                            .foregroundStyle(Color.vlTextSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                content
            }
            .padding(.horizontal, VLPage.horizontal)
            .padding(.top, VLPage.top)
            .padding(.bottom, VLPage.bottom)
            .frame(maxWidth: VLPage.width, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .tint(.vlAccent)
        .toggleStyle(.switch)
    }
}

/// A titled card of rows, separated by dashed lines.
private struct SettingsGroup<Content: View>: View {
    let title: String
    var trailing: AnyView? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.vl(13)).foregroundStyle(Color.vlTextSecondary)
                Spacer()
                if let trailing { trailing }
            }
            .padding(.horizontal, 4)
            VStack(spacing: 0) { content }
                .background(Color.vlCardBg, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.vlCardBorder, lineWidth: 1))
        }
    }
}

/// Whether the Zibi browser extension is talking to this app (it names Google Meet speakers).
private struct MeetExtensionRow: View {
    @ObservedObject var bridge: MeetExtensionBridge

    var body: some View {
        SettingsRow(icon: "person.2.wave.2", title: "Google Meet speaker names", subtitle: subtitle) {
            HStack(spacing: 6) {
                Circle()
                    .fill(bridge.isConnected ? Color.vlSuccess : Color.vlTextSecondary.opacity(0.5))
                    .frame(width: 7, height: 7)
                Text(bridge.isConnected ? "Connected" : "Not connected")
                    .font(.vl(12, .medium))
                    .foregroundStyle(bridge.isConnected ? Color.vlTextPrimary : Color.vlTextSecondary)
            }
        }
    }

    private var subtitle: String {
        guard bridge.isConnected else {
            return bridge.port == nil
                ? "Panda couldn't open its local link for the browser extension."
                : "Add the Panda extension to Chrome to put real names on the other side of Google Meet calls. It only talks to Panda on this Mac."
        }
        if bridge.inMeeting {
            let people = bridge.participantCount == 1 ? "1 other person" : "\(bridge.participantCount) other people"
            return "In \(bridge.meetingTitle ?? "a Google Meet call") with \(people). Transcripts show their names."
        }
        return "The extension is on. Join a Google Meet call and record it in Panda to see names."
    }
}

private struct SettingsRow<Control: View>: View {
    var icon: String? = nil
    let title: String
    var subtitle: String? = nil
    var titleColor: Color = .vlTextPrimary
    @ViewBuilder var control: Control

    var body: some View {
        HStack(spacing: 14) {
            if let icon {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(Color.vlControlBg)
                    Image(systemName: icon).font(.vl(13)).foregroundStyle(Color.vlTextSecondary)
                }
                .frame(width: 32, height: 32)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.vl(13.5, .medium)).foregroundStyle(titleColor)
                if let subtitle {
                    Text(subtitle)
                        .font(.vl(12))
                        .foregroundStyle(Color.vlTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            control
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }
}

private struct DashedDivider: View {
    var body: some View {
        GeometryReader { geo in
            Path { path in
                path.move(to: .zero)
                path.addLine(to: CGPoint(x: geo.size.width, y: 0))
            }
            .stroke(Color.vlControlBorder, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        }
        .frame(height: 1)
        .padding(.horizontal, 16)
    }
}

private struct SettingsTextField: View {
    let placeholder: String
    @Binding var text: String
    var width: CGFloat = 240

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(.vl(13))
            .foregroundStyle(Color.vlTextPrimary)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(width: width)
            .background(Color.vlControlBg, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.vlControlBorder, lineWidth: 1))
    }
}

// MARK: - Preferences

private struct PreferencesPage: View {
    @ObservedObject var appState: AppState
    let recorderSupportsSystemAudio: Bool
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginMessage: String?

    var body: some View {
        SettingsPageScaffold(title: "Preferences") {
            SettingsGroup(title: "General") {
                SettingsRow(icon: "power", title: "Open Panda when you log in",
                            subtitle: loginMessage ?? "Panda starts automatically when you log in") {
                    Toggle("", isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin)).labelsHidden()
                }
                DashedDivider()
                SettingsRow(icon: "macwindow", title: "Open notes window at launch",
                            subtitle: "Otherwise Panda starts quietly in the menu bar") {
                    Toggle("", isOn: $appState.openNotesAtLaunch).labelsHidden()
                }
            }

            SettingsGroup(title: "Meetings") {
                SettingsRow(icon: "speaker.wave.2", title: "Transcribe other participants",
                            subtitle: recorderSupportsSystemAudio
                                ? "Captures your Mac's audio (Zoom, Meet, Teams…) as “Them”. Off = your mic only."
                                : "Needs macOS 14.2 or later — only your mic is transcribed on this Mac.") {
                    Toggle("", isOn: $appState.captureSystemAudio).labelsHidden()
                        .disabled(!recorderSupportsSystemAudio)
                }
                DashedDivider()
                SettingsRow(icon: "sparkles", title: "Write notes automatically",
                            subtitle: "Generate AI notes as soon as a meeting stops (uses Settings → AI Polish)") {
                    Toggle("", isOn: $appState.autoGenerateNotes).labelsHidden()
                }
                DashedDivider()
                MeetExtensionRow(bridge: .shared)
                DashedDivider()
                SettingsRow(icon: "icloud.and.arrow.up", title: "Send meetings to your account",
                            subtitle: "Each meeting's title, AI notes and transcript go to your account, so Oplo can read them. Your typed notes and audio stay on this Mac.") {
                    Toggle("", isOn: $appState.syncNotesToAccount).labelsHidden()
                }
            }

            SettingsGroup(title: "Privacy") {
                SettingsRow(icon: "waveform.slash", title: "Audio is never stored",
                            subtitle: "Meetings are transcribed live; only the transcript and notes are saved. Let people know when you're taking notes.") {
                    EmptyView()
                }
            }
        }
        .onAppear { launchAtLogin = SMAppService.mainApp.status == .enabled }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginMessage = SMAppService.mainApp.status == .requiresApproval
                ? "Approve Panda in System Settings → General → Login Items"
                : nil
        } catch {
            loginMessage = "Couldn't change this: \(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

// MARK: - Profile

private struct ProfilePage: View {
    @ObservedObject var appState: AppState
    @ObservedObject var store: NotesStore
    @ObservedObject var account: AccountManager
    @State private var exportStatus: String?
    @State private var isExporting = false
    @State private var confirmDelete = false
    @State private var confirmLogout = false

    var body: some View {
        SettingsPageScaffold(title: "Profile",
                             subtitle: "Your Panda account, and a little about you so Panda writes better notes.") {
            if let session = account.session {
                SettingsGroup(title: "Account") {
                    SettingsRow(icon: "person.crop.circle", title: session.name ?? "Your account",
                                subtitle: PhoneCountries.displayE164(session.phone)) {
                        Button("Log out") { confirmLogout = true }
                            .buttonStyle(.plain)
                            .font(.vl(12, .medium))
                            .foregroundStyle(Color.vlError)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.vlError.opacity(0.6), lineWidth: 1))
                    }
                }
            }

            SettingsGroup(title: "About you") {
                SettingsRow(title: "Full name") {
                    SettingsTextField(placeholder: "Your name", text: $appState.profileName)
                }
                DashedDivider()
                SettingsRow(title: "Job title") {
                    SettingsTextField(placeholder: "Investing Partner", text: $appState.profileJobTitle)
                }
            }

            SettingsGroup(title: "Your company") {
                SettingsRow(title: "Company name") {
                    SettingsTextField(placeholder: "Acme Inc.", text: $appState.profileCompany)
                }
                DashedDivider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Company description")
                        .font(.vl(13.5, .medium))
                        .foregroundStyle(Color.vlTextPrimary)
                    Text("Panda takes this into account when summarizing your meetings")
                        .font(.vl(12))
                        .foregroundStyle(Color.vlTextSecondary)
                    TextEditor(text: $appState.profileCompanyAbout)
                        .font(.vl(13))
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .frame(minHeight: 80)
                        .background(Color.vlControlBg, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.vlControlBorder, lineWidth: 1))
                }
                .padding(16)
            }

            SettingsGroup(title: "Your data") {
                SettingsRow(title: "Export notes",
                            subtitle: exportStatus ?? "Save every note — AI notes, your notes and transcript — as Markdown files") {
                    Button(isExporting ? "Exporting…" : "Export…", action: export)
                        .buttonStyle(VLSecondaryButtonStyle())
                        .disabled(isExporting || store.notes.isEmpty)
                }
            }

            SettingsGroup(title: "Danger zone") {
                SettingsRow(title: "Delete all notes",
                            subtitle: "Permanently delete every note, transcript and folder on this Mac. This cannot be undone.") {
                    Button("Delete all notes") { confirmDelete = true }
                        .buttonStyle(.plain)
                        .font(.vl(12, .medium))
                        .foregroundStyle(Color.vlError)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.vlError.opacity(0.6), lineWidth: 1))
                        .disabled(store.notes.isEmpty)
                }
            }
        }
        // Shows the truth when the page opens: a session that ended elsewhere signs out here.
        .task { await account.ensureFreshToken() }
        .logoutConfirmation(isPresented: $confirmLogout, account: account)
        .alert("Delete all \(store.notes.count) notes?", isPresented: $confirmDelete) {
            Button("Delete everything", role: .destructive) {
                Task { await store.deleteEverything() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every note, transcript and folder is deleted from this Mac. This cannot be undone.")
        }
    }

    private func export() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.message = "Choose a folder for your Panda notes"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let destination = folder.appendingPathComponent("Panda Notes", isDirectory: true)
        isExporting = true
        Task {
            do {
                let count = try await store.exportMarkdown(to: destination)
                exportStatus = "Exported \(count) note\(count == 1 ? "" : "s") to \(destination.path)"
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            } catch {
                exportStatus = "Export failed: \(error.localizedDescription)"
            }
            isExporting = false
        }
    }
}

private extension View {
    /// "Log out of Zibi?" — logging out goes back to the landing page; notes stay on the Mac.
    func logoutConfirmation(isPresented: Binding<Bool>, account: AccountManager) -> some View {
        alert("Log out of Panda?", isPresented: isPresented) {
            Button("Log out", role: .destructive) { account.signOut() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You'll need your phone number and a code to sign in again. Your notes stay on this Mac.")
        }
    }
}

// MARK: - Calendar

private struct CalendarSettingsPage: View {
    @ObservedObject var appState: AppState
    @ObservedObject var calendar: CalendarService
    @State private var confirmDisconnect = false

    var body: some View {
        SettingsPageScaffold(title: "Calendar",
                             subtitle: "Panda reads your Mac's Calendar to show what's coming up and name your notes.") {
            SettingsGroup(title: "Display") {
                SettingsRow(icon: "calendar.badge.clock", title: "Show upcoming meetings",
                            subtitle: "Show “Coming up” with your next meetings on Home") {
                    Toggle("", isOn: $appState.showUpcomingMeetings).labelsHidden()
                }
                DashedDivider()
                SettingsRow(icon: "person.crop.circle.badge.xmark", title: "Show events with no participants",
                            subtitle: "“Coming up” will include events without participants or a video link") {
                    Toggle("", isOn: Binding(
                        get: { appState.showEventsWithoutParticipants },
                        set: { appState.showEventsWithoutParticipants = $0; calendar.reload() }
                    )).labelsHidden()
                }
            }

            SettingsGroup(title: "Permissions") {
                SettingsRow(icon: "calendar", title: "Calendar access",
                            subtitle: calendar.isAuthorized
                                ? "Panda can read your events (it never changes them)"
                                : appState.calendarDisconnected
                                    ? "Disconnected: Panda doesn't read your calendar"
                                    : "Allow Panda to read your calendar events") {
                    if calendar.isAuthorized {
                        HStack(spacing: 10) {
                            Label("Allowed", systemImage: "checkmark")
                                .font(.vl(12))
                                .foregroundStyle(Color.vlSuccess)
                            Button("Disconnect") { confirmDisconnect = true }
                                .buttonStyle(VLSecondaryButtonStyle())
                        }
                    } else if calendar.accessDenied {
                        Button("Open System Settings") { NSWorkspace.shared.open(SystemPrefsURL.calendars) }
                            .buttonStyle(VLSecondaryButtonStyle())
                    } else {
                        Button(appState.calendarDisconnected ? "Connect" : "Allow access") {
                            Task { await calendar.requestAccess() }
                        }
                        .buttonStyle(VLAccentButtonStyle())
                    }
                }
            }
            .alert("Disconnect your calendar?", isPresented: $confirmDisconnect) {
                Button("Disconnect", role: .destructive) { calendar.disconnect() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Panda stops reading your events: no “Coming up” and no meeting reminders. macOS also removes Panda's calendar access. You can connect again any time.")
            }

            if calendar.isAuthorized {
                SettingsGroup(title: "Visible calendars",
                              trailing: AnyView(
                                Button("Reset") { appState.hiddenCalendarIDs = []; calendar.reload() }
                                    .buttonStyle(.plain)
                                    .font(.vl(12))
                                    .foregroundStyle(Color.vlAccentHover)
                              )) {
                    ForEach(Array(calendar.calendars.enumerated()), id: \.element.calendarIdentifier) { index, cal in
                        if index > 0 { DashedDivider() }
                        HStack(spacing: 12) {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color(cgColor: cal.cgColor ?? CGColor(gray: 0.5, alpha: 1)))
                                .frame(width: 12, height: 12)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(cal.title).font(.vl(13.5)).foregroundStyle(Color.vlTextPrimary)
                                Text(cal.source.title).font(.vl(11)).foregroundStyle(Color.vlTextSecondary)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { !appState.hiddenCalendarIDs.contains(cal.calendarIdentifier) },
                                set: { calendar.setCalendar(cal, visible: $0) }
                            )).labelsHidden()
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                    }
                    DashedDivider()
                    Text("Don't see a calendar? Add your Google or Outlook account in System Settings → Internet Accounts.")
                        .font(.vl(12))
                        .foregroundStyle(Color.vlTextSecondary)
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

// MARK: - Notifications

private struct NotificationsSettingsPage: View {
    @ObservedObject var appState: AppState
    let notifier: MeetingNotifier?
    @State private var permission: UNAuthorizationStatus = .notDetermined

    var body: some View {
        SettingsPageScaffold(title: "Notifications") {
            SettingsGroup(title: "Meeting notifications") {
                SettingsRow(title: "Scheduled meetings",
                            subtitle: "Show a notification 1 minute before meetings in your Calendar start") {
                    Toggle("", isOn: Binding(
                        get: { appState.notifyScheduledMeetings },
                        set: { appState.notifyScheduledMeetings = $0; if $0 { askPermission() } }
                    )).labelsHidden()
                }
                DashedDivider()
                SettingsRow(title: "Auto-detected meetings",
                            subtitle: "Show a notification when a call starts. You can mute specific apps below.") {
                    Toggle("", isOn: Binding(
                        get: { appState.notifyDetectedMeetings },
                        set: { appState.notifyDetectedMeetings = $0; if $0 { askPermission() } }
                    )).labelsHidden()
                }
                if appState.notifyDetectedMeetings {
                    HStack(alignment: .top, spacing: 12) {
                        Rectangle().fill(Color.vlControlBorder).frame(width: 2)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Don't notify me when a call is detected in these apps:")
                                .font(.vl(12.5, .medium))
                                .foregroundStyle(Color.vlTextPrimary)
                            Menu {
                                ForEach(CallApp.common) { app in
                                    Button {
                                        toggleMuted(app)
                                    } label: {
                                        if appState.detectionMutedApps.contains(app.bundleID) {
                                            Label(app.name, systemImage: "checkmark")
                                        } else {
                                            Text(app.name)
                                        }
                                    }
                                }
                            } label: {
                                Text(mutedSummary)
                                    .font(.vl(12.5))
                                    .foregroundStyle(appState.detectionMutedApps.isEmpty ? Color.vlTextSecondary : Color.vlTextPrimary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .menuStyle(.borderlessButton)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(Color.vlControlBg, in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.vlControlBorder, lineWidth: 1))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
                }
            }

            SettingsGroup(title: "Permission") {
                SettingsRow(icon: "bell.badge", title: "macOS notifications",
                            subtitle: permissionText) {
                    if permission == .authorized || permission == .provisional {
                        Label("Allowed", systemImage: "checkmark")
                            .font(.vl(12))
                            .foregroundStyle(Color.vlSuccess)
                    } else if permission == .denied {
                        Button("Open System Settings") { NSWorkspace.shared.open(SystemPrefsURL.notifications) }
                            .buttonStyle(VLSecondaryButtonStyle())
                    } else {
                        Button("Allow") { askPermission() }
                            .buttonStyle(VLAccentButtonStyle())
                    }
                }
            }
        }
        .task { await refreshPermission() }
    }

    private var mutedSummary: String {
        let names = CallApp.common.filter { appState.detectionMutedApps.contains($0.bundleID) }.map(\.name)
        return names.isEmpty ? "Select apps…" : names.joined(separator: ", ")
    }

    private var permissionText: String {
        switch permission {
        case .authorized, .provisional: return "Panda can show meeting notifications"
        case .denied: return "Notifications are off for Panda — turn them on in System Settings"
        default: return "Allow notifications so Panda can remind you to take notes"
        }
    }

    private func toggleMuted(_ app: CallApp) {
        if appState.detectionMutedApps.contains(app.bundleID) {
            appState.detectionMutedApps.remove(app.bundleID)
        } else {
            appState.detectionMutedApps.insert(app.bundleID)
        }
    }

    private func askPermission() {
        notifier?.requestAuthorizationIfNeeded()
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await refreshPermission()
        }
    }

    private func refreshPermission() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        permission = settings.authorizationStatus
    }
}
