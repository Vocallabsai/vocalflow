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
    case billing
    case workspace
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
                case .billing:       BillingSettingsPage(store: store, appState: appState)
                case .workspace:     WorkspaceSettingsPage { router.route = .settings(.billing) }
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
            .padding(.bottom, 18)

            // Scrolls when the window is shorter than the list (the app's smallest is 560 pt), so
            // "Back to notes" and "Log out" stay in view.
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 2) {
                    profileHeader.padding(.bottom, 18)

                    item("Preferences", "slider.horizontal.3", .preferences)
                    item("Profile", "person", .profile)
                    item("Workspace", "person.2", .workspace)
                    item("Calendar", "calendar", .calendar)
                    item("Notifications", "bell", .notifications)
                    item("Billing", "creditcard", .billing)

                    sectionLabel("Voice typing")
                    item("Dictation", "waveform", .voice(.dictation))
                    item("Transcription", "text.bubble", .voice(.transcription))
                    item("AI Polish", "sparkles", .voice(.aiPolish))
                    item("Dictionary", "character.book.closed", .voice(.focusWords))

                    sectionLabel("App")
                    item("Permissions", "lock.shield", .voice(.permissions))
                    item("About", "info.circle", .voice(.about))
                }
                .padding(.bottom, 8)
            }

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
        .frame(width: 232)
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
            .padding(.top, 20)
            .padding(.bottom, 6)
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
            .padding(.vertical, 8)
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
            VStack(alignment: .leading, spacing: 32) {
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
        VStack(alignment: .leading, spacing: 10) {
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

/// Whether the AgentPanda browser extension is talking to this app (it names Google Meet speakers).
private struct MeetExtensionRow: View {
    @ObservedObject var bridge: MeetExtensionBridge

    var body: some View {
        SettingsRow(icon: "person.2.wave.2", title: "Speaker names in Chrome calls", subtitle: subtitle) {
            if bridge.isConnected {
                HStack(spacing: 6) {
                    Circle().fill(Color.vlSuccess).frame(width: 7, height: 7)
                    Text("Connected").font(.vl(12, .medium)).foregroundStyle(Color.vlTextPrimary)
                }
            } else {
                Button("Add to Chrome") { MeetExtensionBridge.openWebStore() }
                    .buttonStyle(VLAccentButtonStyle())
            }
        }
    }

    private var subtitle: String {
        guard bridge.isConnected else {
            return bridge.port == nil
                ? "Couldn't open the local link"
                : "Not connected"
        }
        if bridge.inMeeting {
            let people = bridge.participantCount == 1 ? "1 person" : "\(bridge.participantCount) people"
            return "In a call with \(people)"
        }
        return "Extension is on"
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
            VStack(alignment: .leading, spacing: 4) {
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
        .padding(.vertical, 15)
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
                SettingsRow(icon: "power", title: "Open AgentPanda when you log in",
                            subtitle: loginMessage) {
                    Toggle("", isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin)).labelsHidden()
                }
                DashedDivider()
                SettingsRow(icon: "macwindow", title: "Open notes window at launch") {
                    Toggle("", isOn: $appState.openNotesAtLaunch).labelsHidden()
                }
            }

            SettingsGroup(title: "Meetings") {
                SettingsRow(icon: "speaker.wave.2", title: "Transcribe other participants",
                            subtitle: recorderSupportsSystemAudio
                                ? "Zoom, Meet, Teams…"
                                : "Needs macOS 14.2 or later") {
                    Toggle("", isOn: $appState.captureSystemAudio).labelsHidden()
                        .disabled(!recorderSupportsSystemAudio)
                }
                DashedDivider()
                SettingsRow(icon: "sparkles", title: "Write notes automatically",
                            subtitle: "When a meeting ends") {
                    Toggle("", isOn: $appState.autoGenerateNotes).labelsHidden()
                }
                DashedDivider()
                MeetExtensionRow(bridge: .shared)
                DashedDivider()
                SettingsRow(icon: "icloud.and.arrow.up", title: "Send meetings to your account",
                            subtitle: "Notes, transcripts and attendance, never audio") {
                    Toggle("", isOn: $appState.syncNotesToAccount).labelsHidden()
                }
            }

            SettingsGroup(title: "Privacy") {
                SettingsRow(icon: "waveform.slash", title: "Audio is never stored",
                            subtitle: "Only the words are saved") {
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
                ? "Approve AgentPanda in System Settings → General → Login Items"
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
        SettingsPageScaffold(title: "Profile") {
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
                    Text("Used in your meeting notes")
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
                            subtitle: exportStatus ?? "As Markdown files") {
                    Button(isExporting ? "Exporting…" : "Export…", action: export)
                        .buttonStyle(VLSecondaryButtonStyle())
                        .disabled(isExporting || store.notes.isEmpty)
                }
            }

            SettingsGroup(title: "Danger zone") {
                SettingsRow(title: "Delete all notes",
                            subtitle: "Can't be undone") {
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
        panel.message = "Choose a folder for your AgentPanda notes"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let destination = folder.appendingPathComponent("AgentPanda Notes", isDirectory: true)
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
    /// "Log out of AgentPanda?" — logging out goes back to the landing page; notes stay on the Mac.
    func logoutConfirmation(isPresented: Binding<Bool>, account: AccountManager) -> some View {
        alert("Log out of AgentPanda?", isPresented: isPresented) {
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
        SettingsPageScaffold(title: "Calendar") {
            SettingsGroup(title: "Display") {
                SettingsRow(icon: "calendar.badge.clock", title: "Show upcoming meetings",
                            subtitle: "On Home") {
                    Toggle("", isOn: $appState.showUpcomingMeetings).labelsHidden()
                }
                DashedDivider()
                SettingsRow(icon: "person.crop.circle.badge.xmark", title: "Show events with no participants") {
                    Toggle("", isOn: Binding(
                        get: { appState.showEventsWithoutParticipants },
                        set: { appState.showEventsWithoutParticipants = $0; calendar.reload() }
                    )).labelsHidden()
                }
            }

            SettingsGroup(title: "Permissions") {
                SettingsRow(icon: "calendar", title: "Calendar access",
                            subtitle: calendar.isAuthorized
                                ? "Read only"
                                : appState.calendarDisconnected
                                    ? "Disconnected"
                                    : "Not allowed yet") {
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
                Text("No “Coming up” or reminders until you connect again.")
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
                    Text("Missing one? Add it in System Settings → Internet Accounts.")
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
                            subtitle: "1 minute before") {
                    Toggle("", isOn: Binding(
                        get: { appState.notifyScheduledMeetings },
                        set: { appState.notifyScheduledMeetings = $0; if $0 { askPermission() } }
                    )).labelsHidden()
                }
                DashedDivider()
                SettingsRow(title: "Auto-detected meetings",
                            subtitle: "When a call starts") {
                    Toggle("", isOn: Binding(
                        get: { appState.notifyDetectedMeetings },
                        set: { appState.notifyDetectedMeetings = $0; if $0 { askPermission() } }
                    )).labelsHidden()
                }
                if appState.notifyDetectedMeetings {
                    HStack(alignment: .top, spacing: 12) {
                        Rectangle().fill(Color.vlControlBorder).frame(width: 2)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Mute these apps")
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
                    .frame(maxWidth: .infinity, alignment: .leading)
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

    /// Only when something needs doing: "Allowed" already shows when they're on.
    private var permissionText: String? {
        switch permission {
        case .authorized, .provisional: return nil
        case .denied: return "Off in System Settings"
        default: return "Needed for reminders"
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

// MARK: - Billing

/// Plans and prices, laid out like Granola's billing page (the user's screenshots, 2026-12-23).
/// Business is paid a month at a time through Veyro (Billing.swift): $14 in rupees at the day's
/// rate plus 18% GST, with a GST invoice. The table lists only what the app really has (the user's
/// rule: no "admin controls" and the like).
private struct BillingSettingsPage: View {
    @ObservedObject var store: NotesStore
    @ObservedObject var appState: AppState
    @ObservedObject private var billing = BillingStore.shared
    @ObservedObject private var meter = UsageMeter.shared
    /// The plan being bought in the checkout sheet.
    @State private var checkoutPlan: PlanTier?
    @State private var invoiceMessage: String?

    var body: some View {
        SettingsPageScaffold(title: "Billing") {
            SettingsGroup(title: "Active plan") {
                HStack(alignment: .center, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(tier.name).vlHeading(22).foregroundStyle(Color.vlTextPrimary)
                            Text(isPaid ? "Active" : "Free")
                                .font(.vl(11.5, .bold))
                                .foregroundStyle(isPaid ? Color.vlAccent : Color.vlTextSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .overlay(Capsule().stroke(isPaid ? Color.vlAccent.opacity(0.6) : Color.vlControlBorder,
                                                          lineWidth: 1))
                        }
                        Text(planLine).font(.vl(12)).foregroundStyle(Color.vlTextSecondary)
                    }
                    Spacer(minLength: 12)
                }
                .padding(16)
                DashedDivider()
                // Renew the plan in force, or move up from Basic to Business (Enterprise is in the
                // table below).
                let next: PlanTier = isPaid ? tier : .business
                SettingsRow(icon: isPaid ? "arrow.clockwise" : "arrow.up.circle",
                            title: isPaid ? "Add a month of \(tier.name)" : "Upgrade to AgentPanda Business",
                            subtitle: priceLine(for: next)) {
                    Button(isPaid ? "Renew" : "Upgrade") { checkoutPlan = next }
                        .buttonStyle(VLAccentButtonStyle())
                        .disabled(!(billing.status?.isBuyable(next) ?? false))
                }
            }

            SettingsGroup(title: "Workspace") {
                HStack(spacing: 0) {
                    stat("Team members", "1")
                    statDivider
                    stat("Your meetings", "\(meetingCount)")
                    statDivider
                    stat("Used today", usedToday)
                }
            }

            if !billing.payments.isEmpty {
                payments
            }

            SettingsGroup(title: "Compare plans") {
                PlanTable(status: billing.status, tier: tier) { checkoutPlan = $0 }
            }

            SettingsGroup(title: "Contact sales") {
                SettingsRow(icon: "building.2", title: "AgentPanda for your team", subtitle: "Custom pricing") {
                    Button("Talk to us") { BillingPlan.enterprise.contactSales() }
                        .buttonStyle(VLSecondaryButtonStyle())
                }
            }
        }
        .task {
            await billing.refresh()
            await billing.loadPayments()
        }
        .sheet(item: $checkoutPlan) { plan in
            CheckoutSheet(billing: billing, plan: plan, price: billing.status?.price(for: plan),
                          isRenewal: plan == tier, fallbackName: appState.profileName) { checkoutPlan = nil }
        }
    }

    /// Past payments, newest first, each with its GST invoice once Veyro has raised it.
    private var payments: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsGroup(title: "Payments") {
                ForEach(Array(billing.payments.enumerated()), id: \.element.id) { index, receipt in
                    if index > 0 { DashedDivider() }
                    SettingsRow(icon: "doc.text",
                                title: receipt.paidAt.map(BillingFormat.day) ?? receipt.tier.name,
                                subtitle: "\(BillingFormat.rupees(receipt.chargePaise)) · 1 month of \(receipt.tier.name)") {
                        if receipt.invoiceNumber != nil {
                            InvoiceButton(billing: billing, paymentID: receipt.paymentId,
                                          invoiceNumber: receipt.invoiceNumber, message: $invoiceMessage)
                        } else {
                            Text(receipt.credited ? "Invoice soon" : "Confirming")
                                .font(.vl(12))
                                .foregroundStyle(Color.vlTextSecondary)
                        }
                    }
                }
            }
            if let invoiceMessage {
                Text(invoiceMessage).font(.vl(12)).foregroundStyle(Color.vlError).padding(.horizontal, 4)
            }
        }
    }

    private var tier: PlanTier { billing.tier }
    private var isPaid: Bool { tier != .basic }

    private var planLine: String {
        if isPaid, let until = billing.status?.paidUntil { return "Until \(BillingFormat.day(until))" }
        return "1 team member"
    }

    /// A month of `plan`: "₹1,533 a month, GST included" in India, the region's money elsewhere.
    private func priceLine(for plan: PlanTier) -> String {
        if let status = billing.status, let price = status.price(for: plan) {
            guard status.isBuyable(plan) else { return "Payments open soon" }
            return BillingRegion.isIndia
                ? "\(BillingFormat.rupees(price.chargePaise)) a month, GST included"
                : "\(BillingFormat.planPrice(price, usdCents: price.usdCents, rates: status.usdRates)) a month"
        }
        if let error = billing.loadError {
            return error.status == 404 ? "Payments open soon" : error.userMessage
        }
        return plan == .enterprise ? "$35 a month" : "$14 a month"
    }

    private var meetingCount: Int { store.notes.filter { $0.startedAt != nil }.count }

    private var usedToday: String {
        _ = meter.revision
        let used = UsageMeter.duration(meter.usedToday())
        guard let limit = meter.limit else { return "\(used) · no limit" }
        return "\(used) of \(UsageMeter.duration(limit))"
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.vl(12)).foregroundStyle(Color.vlTextSecondary)
            Text(value)
                .font(.vl(20, .bold))
                .foregroundStyle(Color.vlTextPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    private var statDivider: some View {
        Rectangle().fill(Color.vlCardBorder).frame(width: 1).padding(.vertical, 12)
    }
}

/// A column of the plans table.
private enum BillingPlan: CaseIterable {
    case basic, business, enterprise

    var name: String {
        switch self {
        case .basic: return "Basic"
        case .business: return "Business"
        case .enterprise: return "Enterprise"
        }
    }

    /// Opens an email to sales about this plan.
    func contactSales() {
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.path = "support@vocallabs.ai"
        parts.queryItems = [URLQueryItem(name: "subject", value: "AgentPanda \(name)")]
        if let url = parts.url { NSWorkspace.shared.open(url) }
    }
}

/// What each plan has: a tick, a cross or a few words.
private enum PlanCell {
    case yes, no
    case text(String)
}

/// "Compare plans": a row per feature, a column per plan. Enterprise is picked out and marked
/// "Recommended" (the user wants people to pick it, 2026-12-23), and bought with Upgrade like
/// Business. What Enterprise adds is team workspaces (whole team) and what the team provides
/// (dedicated support, a setup call, a word list set up for the team).
private struct PlanTable: View {
    let status: BillingStatus?
    let tier: PlanTier
    /// Opens the checkout for a month of the plan.
    let upgrade: (PlanTier) -> Void

    private static let headerHeight: CGFloat = 132
    /// Basic in rupees: nothing.
    private static let free = BillingPrice(usdCents: 0, fxRate: 1, rateDate: nil, basePaise: 0, gstPaise: 0, chargePaise: 0)
    private static let rowHeight: CGFloat = 44
    private static let planWidth: CGFloat = 120

    private static let features: [(name: String, cells: [PlanCell])] = [
        ("Dictation in any app", [.yes, .yes, .yes]),
        ("Meeting notes", [.yes, .yes, .yes]),
        ("Names in Meet, Zoom and Teams", [.yes, .yes, .yes]),
        ("Ask your notes", [.yes, .yes, .yes]),
        ("Transcription a day", [.text("12 hours"), .text("16 hours"), .text("No limit")]),
        ("AI requests a day", [.text("1,000"), .text("No limit"), .text("No limit")]),
        ("GST invoice", [.no, .yes, .yes]),
        ("Team members", [.text("Just you"), .text("Just you"), .text("Whole team")]),
        ("Dedicated support", [.no, .no, .yes]),
        ("Team setup call", [.no, .no, .yes]),
        ("Team word list", [.no, .no, .yes]),
    ]

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Features")
                    .vlLabel()
                    .foregroundStyle(Color.vlTextSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(.bottom, 12)
                    .frame(height: Self.headerHeight)
                ForEach(Self.features.indices, id: \.self) { row in
                    Text(Self.features[row].name)
                        .font(.vl(13))
                        .foregroundStyle(Color.vlTextPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: Self.rowHeight)
                        .overlay(alignment: .top) { rule }
                }
            }
            .padding(.leading, 16)

            ForEach(Array(BillingPlan.allCases.enumerated()), id: \.offset) { column, plan in
                VStack(spacing: 0) {
                    header(plan).frame(height: Self.headerHeight)
                    ForEach(Self.features.indices, id: \.self) { row in
                        cell(Self.features[row].cells[column])
                            .frame(maxWidth: .infinity)
                            .frame(height: Self.rowHeight)
                            .overlay(alignment: .top) { rule }
                    }
                }
                .frame(width: Self.planWidth)
                .background {
                    if plan == .enterprise {
                        RoundedRectangle(cornerRadius: 12).fill(Color.vlAccent.opacity(0.08))
                    }
                }
                .overlay {
                    if plan == .enterprise {
                        RoundedRectangle(cornerRadius: 12).stroke(Color.vlAccent.opacity(0.8), lineWidth: 1.5)
                    }
                }
                .overlay(alignment: .top) {
                    if plan == .enterprise {
                        Text("Recommended")
                            .font(.vl(10.5, .bold))
                            .foregroundStyle(Color.vlOnAccent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.vlAccent))
                            .fixedSize()
                            .offset(y: -10)
                    }
                }
            }
        }
        .padding(.top, 20)
        .padding(.bottom, 8)
        .padding(.trailing, 8)
    }

    private var rule: some View {
        Rectangle().fill(Color.vlCardBorder).frame(height: 1)
    }

    /// "₹1,411" in India (from the server's price), "$14" elsewhere or until it has loaded.
    private func price(_ plan: BillingPlan) -> String {
        let rates = status?.usdRates
        switch plan {
        case .basic: return BillingFormat.planPrice(status?.price.map { _ in Self.free }, usdCents: 0, rates: rates)
        case .business: return BillingFormat.planPrice(status?.price, usdCents: 1400, rates: rates)
        case .enterprise: return BillingFormat.planPrice(status?.enterprisePrice, usdCents: 3500, rates: rates)
        }
    }

    private func header(_ plan: BillingPlan) -> some View {
        VStack(spacing: 6) {
            Text(plan.name).vlLabel().foregroundStyle(plan == .enterprise ? Color.vlAccent : Color.vlTextSecondary)
            Text(price(plan))
                .vlHeading(26)
                .foregroundStyle(Color.vlTextPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text("per month").font(.vl(11)).foregroundStyle(Color.vlTextSecondary)
            Group {
                switch plan {
                case .basic:
                    Text(tier == .basic ? "Current plan" : " ")
                        .font(.vl(12))
                        .foregroundStyle(Color.vlTextSecondary)
                        .padding(.vertical, 6)
                case .business:
                    if tier != .basic {
                        Text(tier == .business ? "Current plan" : " ")
                            .font(.vl(12))
                            .foregroundStyle(Color.vlAccent)
                            .padding(.vertical, 6)
                    } else {
                        Button("Upgrade") { upgrade(.business) }
                            .buttonStyle(VLSecondaryButtonStyle())
                            .disabled(!(status?.isBuyable(.business) ?? false))
                    }
                case .enterprise:
                    if tier == .enterprise {
                        Text("Current plan")
                            .font(.vl(12))
                            .foregroundStyle(Color.vlAccent)
                            .padding(.vertical, 6)
                    } else {
                        // Bought like Business (the user's call, 2026-12-23: "upgrade hi daalo").
                        Button("Upgrade") { upgrade(.enterprise) }
                            .buttonStyle(VLAccentButtonStyle())
                            .disabled(!(status?.isBuyable(.enterprise) ?? false))
                    }
                }
            }
            .padding(.top, 6)
        }
        .padding(.top, 14)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private func cell(_ value: PlanCell) -> some View {
        switch value {
        case .yes:
            Image(systemName: "checkmark")
                .font(.vl(12, .bold))
                .foregroundStyle(Color.vlAccent)
                .accessibilityLabel("Included")
        case .no:
            Image(systemName: "xmark")
                .font(.vl(11))
                .foregroundStyle(Color.vlTextSecondary.opacity(0.6))
                .accessibilityLabel("Not included")
        case .text(let words):
            Text(words).font(.vl(12.5)).foregroundStyle(Color.vlTextPrimary)
        }
    }
}

/// Paying for a month of Business or Enterprise: the invoice details (email and state, and a GSTIN
/// and address for a business), then the PhonePe checkout in the browser while this sheet waits for
/// the payment to land.
private struct CheckoutSheet: View {
    @ObservedObject var billing: BillingStore
    let plan: PlanTier
    let price: BillingPrice?
    let isRenewal: Bool
    let close: () -> Void
    @State private var customer: BillingCustomer
    @State private var invoiceMessage: String?

    init(billing: BillingStore, plan: PlanTier, price: BillingPrice?, isRenewal: Bool, fallbackName: String,
         close: @escaping () -> Void) {
        self.billing = billing
        self.plan = plan
        self.price = price
        self.isRenewal = isRenewal
        self.close = close
        _customer = State(initialValue: BillingDetails.load(fallbackName: fallbackName))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(isRenewal ? "Add a month of \(plan.name)" : "Upgrade to \(plan.name)")
                .vlHeading(24)
                .foregroundStyle(Color.vlTextPrimary)
            switch billing.checkout {
            case .waiting:
                waiting
            case .paid(let until, let paymentID, let invoiceNumber):
                paid(until, paymentID: paymentID, invoiceNumber: invoiceNumber)
            case .idle, .starting, .failed:
                form
            }
        }
        .padding(28)
        .frame(width: 470)
        .background(Color.vlWindowBg)
        .font(.vl(13))
        .tint(.vlAccent)
        .onAppear {
            if case .failed = billing.checkout { billing.reset() }
        }
    }

    // MARK: Form

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let price {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("1 month of \(plan.name)").font(.vl(13.5, .medium)).foregroundStyle(Color.vlTextPrimary)
                        // Outside India the price reads in dollars; the payment is always rupees.
                        Text(BillingRegion.isIndia
                             ? "\(BillingFormat.rupees(price.basePaise)) + \(BillingFormat.rupees(price.gstPaise)) GST"
                             : "Paid in rupees: \(BillingFormat.rupees(price.chargePaise)) with GST")
                            .font(.vl(12)).foregroundStyle(Color.vlTextSecondary)
                    }
                    Spacer()
                    Text(BillingFormat.planPrice(price, usdCents: price.usdCents, rates: billing.status?.usdRates))
                        .font(.vl(20, .bold)).foregroundStyle(Color.vlTextPrimary)
                }
                .padding(14)
                .background(Color.vlCardBg, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.vlCardBorder, lineWidth: 1))
            }

            field("Email") { input("you@example.com", $customer.email) }
            field("Name on the invoice") { input("Your name", $customer.name) }
            field("State") {
                VLPicker(selection: $customer.state,
                         options: [("Choose your state", "")] + GSTStates.all.map { ($0.name, $0.code) })
            }
            Toggle("Buying for a business", isOn: $customer.isBusiness)
                .toggleStyle(.switch)
                .font(.vl(13))
            if customer.isBusiness {
                field("GSTIN") { input("29ABCDE1234F1Z5", $customer.gstin) }
                field("Address") { input("Street", $customer.street) }
                HStack(spacing: 10) {
                    input("City", $customer.city)
                    input("PIN code", $customer.zip).frame(width: 120)
                }
            }

            HStack(spacing: 10) {
                Group {
                    if case .failed(let message) = billing.checkout {
                        Text(message).foregroundStyle(Color.vlError)
                    } else if let problem = customer.problem {
                        Text(problem).foregroundStyle(Color.vlTextSecondary)
                    }
                }
                .font(.vl(12))
                .lineLimit(2)
                Spacer(minLength: 8)
                Button("Cancel") { billing.reset(); close() }
                    .buttonStyle(VLSecondaryButtonStyle())
                Button(payTitle) {
                    BillingDetails.save(customer)
                    Task { await billing.startCheckout(customer, plan: plan) }
                }
                .buttonStyle(VLAccentButtonStyle())
                .disabled(customer.problem != nil || price == nil || billing.checkout == .starting)
            }
            .padding(.top, 6)
        }
    }

    private var payTitle: String {
        if billing.checkout == .starting { return "Opening…" }
        return price.map { "Pay \(BillingFormat.rupees($0.chargePaise))" } ?? "Pay"
    }

    private func field<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.vl(12)).foregroundStyle(Color.vlTextSecondary)
            content()
        }
    }

    private func input(_ placeholder: String, _ text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.vl(13))
            .foregroundStyle(Color.vlTextPrimary)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(Color.vlControlBg, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.vlControlBorder, lineWidth: 1))
    }

    // MARK: Waiting and done

    private var waiting: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Finish paying in your browser.").font(.vl(14, .medium)).foregroundStyle(Color.vlTextPrimary)
            }
            Text("This updates by itself once the payment lands.")
                .font(.vl(12)).foregroundStyle(Color.vlTextSecondary)
            HStack(spacing: 10) {
                Spacer()
                Button("Cancel") { billing.reset(); close() }
                    .buttonStyle(VLSecondaryButtonStyle())
                if billing.canReopenCheckout {
                    Button("Open checkout again") { billing.reopenCheckout() }
                        .buttonStyle(VLAccentButtonStyle())
                }
            }
        }
    }

    private func paid(_ until: Date?, paymentID: String, invoiceNumber: String?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").font(.vl(20)).foregroundStyle(Color.vlAccent)
                Text("You're on \(plan.name)").font(.vl(15, .bold)).foregroundStyle(Color.vlTextPrimary)
            }
            Text(until.map { "Until \(BillingFormat.day($0)). The GST invoice comes by email." }
                 ?? "The GST invoice comes by email.")
                .font(.vl(12.5)).foregroundStyle(Color.vlTextSecondary)
            if let invoiceMessage {
                Text(invoiceMessage).font(.vl(12)).foregroundStyle(Color.vlError)
            }
            HStack(spacing: 10) {
                Spacer()
                if invoiceNumber != nil {
                    InvoiceButton(billing: billing, paymentID: paymentID, invoiceNumber: invoiceNumber,
                                  message: $invoiceMessage)
                }
                Button("Done") { billing.reset(); close() }
                    .buttonStyle(VLAccentButtonStyle())
            }
        }
    }
}

/// "Invoice": gets the payment's GST invoice from the server and asks where to save it.
private struct InvoiceButton: View {
    @ObservedObject var billing: BillingStore
    let paymentID: String
    let invoiceNumber: String?
    @Binding var message: String?
    @State private var busy = false

    var body: some View {
        Button(busy ? "Getting…" : "Invoice") { download() }
            .buttonStyle(VLSecondaryButtonStyle())
            .disabled(busy)
    }

    private func download() {
        busy = true
        message = nil
        Task {
            let result = await billing.invoice(for: paymentID)
            busy = false
            switch result {
            case .success(let pdf):
                do {
                    try InvoiceFile.save(pdf, name: InvoiceFile.name(invoiceNumber: invoiceNumber, paymentID: paymentID))
                } catch {
                    message = "Couldn't save the invoice."
                }
            case .failure(let error):
                message = error.userMessage
            }
        }
    }
}

// MARK: - Workspace

/// The open workspace (sidebar switcher): its name, its people and invitations for a team, and
/// leaving or deleting it. Invitations to other people's teams wait at the top.
private struct WorkspaceSettingsPage: View {
    /// Shows the Billing page (teams come with Enterprise).
    let openBilling: () -> Void
    @ObservedObject private var workspaces = WorkspaceStore.shared
    @ObservedObject private var billing = BillingStore.shared
    @State private var name = ""
    @State private var invitePhone = "+91 "
    @State private var inviteName = ""
    @State private var inviteRole = "member"
    @State private var message: String?
    @State private var busy = false
    @State private var creatingTeam = false
    @State private var confirmLeave = false
    @State private var confirmDelete = false

    var body: some View {
        SettingsPageScaffold(title: "Workspace") {
            if !workspaces.invitations.isEmpty {
                SettingsGroup(title: "Invitations") {
                    ForEach(Array(workspaces.invitations.enumerated()), id: \.element.id) { index, invite in
                        if index > 0 { DashedDivider() }
                        SettingsRow(icon: "envelope.open",
                                    title: invite.workspaceName,
                                    subtitle: invite.invitedByName.map { "From \($0)" }) {
                            HStack(spacing: 8) {
                                Button("Decline") { run { await workspaces.decline(invite) } }
                                    .buttonStyle(VLSecondaryButtonStyle())
                                Button("Join") { run { await workspaces.accept(invite) } }
                                    .buttonStyle(VLAccentButtonStyle())
                            }
                        }
                    }
                }
            }

            if let current = workspaces.current {
                SettingsGroup(title: "This workspace") {
                    SettingsRow(title: "Name") {
                        HStack(spacing: 8) {
                            SettingsTextField(placeholder: "Workspace name", text: $name, width: 220)
                                .disabled(!current.isAdmin)
                            if current.isAdmin && trimmedName != current.name && !trimmedName.isEmpty {
                                Button("Save") { run { await workspaces.rename(to: trimmedName) } }
                                    .buttonStyle(VLAccentButtonStyle())
                            }
                        }
                    }
                    DashedDivider()
                    SettingsRow(title: current.isTeam ? "Team" : "Personal",
                                subtitle: current.isTeam ? "Members see the team's meeting notes" : "Just you") {
                        WorkspaceTile(workspace: current, size: 28)
                    }
                }

                if current.isTeam {
                    SettingsGroup(title: "Members") {
                        if workspaces.members.isEmpty {
                            SettingsRow(title: "Loading…") { EmptyView() }
                        }
                        ForEach(Array(workspaces.members.enumerated()), id: \.element.id) { index, member in
                            if index > 0 { DashedDivider() }
                            memberRow(member, admin: current.isAdmin)
                        }
                    }

                    if current.isAdmin && !isEnterprise {
                        // A team made before Enterprise was needed: it stays, new invitations wait.
                        SettingsGroup(title: "Invite") {
                            SettingsRow(icon: "person.badge.plus", title: "Invite your team", subtitle: "With Enterprise") {
                                Button("Upgrade", action: openBilling).buttonStyle(VLAccentButtonStyle())
                            }
                        }
                    } else if current.isAdmin {
                        SettingsGroup(title: "Invite") {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(spacing: 8) {
                                    SettingsTextField(placeholder: "+91 98765 43210", text: $invitePhone, width: 180)
                                    SettingsTextField(placeholder: "Name (optional)", text: $inviteName, width: 160)
                                    VLPicker(selection: $inviteRole, options: [("Member", "member"), ("Admin", "admin")])
                                    Spacer(minLength: 0)
                                    Button(busy ? "Sending…" : "Invite", action: sendInvite)
                                        .buttonStyle(VLAccentButtonStyle())
                                        .disabled(busy || inviteDigits.count < 10)
                                }
                                Text("They join with this phone number.")
                                    .font(.vl(11.5)).foregroundStyle(Color.vlTextSecondary)
                            }
                            .padding(16)
                        }

                        if !workspaces.pendingInvites.isEmpty {
                            SettingsGroup(title: "Waiting to join") {
                                ForEach(Array(workspaces.pendingInvites.enumerated()), id: \.element.id) { index, invite in
                                    if index > 0 { DashedDivider() }
                                    SettingsRow(title: invite.name?.isEmpty == false ? invite.name! : PhoneCountries.displayE164(invite.phone),
                                                subtitle: invite.status == "expired" ? "Expired" : roleTitle(invite.role)) {
                                        Button("Revoke") { run { await workspaces.revoke(invite) } }
                                            .buttonStyle(VLSecondaryButtonStyle())
                                    }
                                }
                            }
                        }
                    }
                } else {
                    SettingsGroup(title: "Team") {
                        if isEnterprise {
                            SettingsRow(icon: "person.2", title: "Work with your team", subtitle: "Make a team workspace") {
                                Button("New team workspace") { creatingTeam = true }
                                    .buttonStyle(VLSecondaryButtonStyle())
                            }
                        } else {
                            SettingsRow(icon: "person.2", title: "Work with your team", subtitle: "With Enterprise") {
                                Button("Upgrade", action: openBilling).buttonStyle(VLAccentButtonStyle())
                            }
                        }
                    }
                }

                if let message {
                    Text(message).font(.vl(12)).foregroundStyle(Color.vlError).padding(.horizontal, 4)
                }

                SettingsGroup(title: "Danger zone") {
                    if current.isTeam && !(current.isAdmin && workspaces.members.count == 1) {
                        SettingsRow(title: "Leave workspace", subtitle: "You lose the team's notes") {
                            dangerButton("Leave") { confirmLeave = true }
                        }
                    }
                    if current.isAdmin {
                        if current.isTeam && !(current.isAdmin && workspaces.members.count == 1) { DashedDivider() }
                        SettingsRow(title: "Delete workspace", subtitle: "Can't be undone") {
                            dangerButton("Delete") { confirmDelete = true }
                        }
                    }
                }
            } else {
                SettingsGroup(title: "Workspaces") {
                    SettingsRow(icon: "person.2", title: "Workspaces open soon", subtitle: "Personal and team workspaces") {
                        EmptyView()
                    }
                }
            }
        }
        .task(id: workspaces.current?.id) {
            name = workspaces.current?.name ?? ""
            message = nil
            if billing.status == nil { await billing.refresh() }
            if workspaces.current?.isTeam == true { await workspaces.loadMembers() }
        }
        .sheet(isPresented: $creatingTeam) {
            CreateWorkspaceSheet(workspaces: workspaces, startAsTeam: true) { creatingTeam = false }
        }
        .alert("Leave \(workspaces.current?.name ?? "this workspace")?", isPresented: $confirmLeave) {
            Button("Leave", role: .destructive) {
                if let me = workspaces.members.first(where: \.isYou) { run { await workspaces.remove(me) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your own notes stay on this Mac. An admin can invite you again.")
        }
        .alert("Delete \(workspaces.current?.name ?? "this workspace")?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { run { await workspaces.deleteCurrent() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Nobody can open it any more. Notes on each Mac stay there.")
        }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var inviteDigits: String { invitePhone.filter(\.isNumber) }
    /// Teams come with Enterprise: making one and inviting people.
    private var isEnterprise: Bool { billing.tier == .enterprise }

    private func roleTitle(_ role: String) -> String { role == "admin" ? "Admin" : "Member" }

    private func memberRow(_ member: WorkspaceMember, admin: Bool) -> some View {
        HStack(spacing: 12) {
            Text(String(member.displayName.prefix(1)).uppercased())
                .font(.vl(12, .bold))
                .foregroundStyle(Color.vlTextPrimary)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color.vlControlBg))
            VStack(alignment: .leading, spacing: 3) {
                Text(member.isYou ? "\(member.displayName) (you)" : member.displayName)
                    .font(.vl(13.5, .medium)).foregroundStyle(Color.vlTextPrimary).lineLimit(1)
                if let phone = member.phone, !phone.isEmpty {
                    Text(PhoneCountries.displayE164(phone)).font(.vl(12)).foregroundStyle(Color.vlTextSecondary)
                }
            }
            Spacer(minLength: 8)
            if admin && !member.isYou {
                VLPicker(selection: Binding(get: { member.role },
                                            set: { role in run { await workspaces.setRole(member, to: role) } }),
                         options: [("Member", "member"), ("Admin", "admin")])
                Button {
                    run { await workspaces.remove(member) }
                } label: {
                    Image(systemName: "xmark").font(.vl(11, .bold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.vlTextSecondary)
                .help("Remove from workspace")
            } else {
                Text(roleTitle(member.role)).font(.vl(12)).foregroundStyle(Color.vlTextSecondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func dangerButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.vl(12, .medium))
            .foregroundStyle(Color.vlError)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.vlError.opacity(0.6), lineWidth: 1))
    }

    private func sendInvite() {
        let phone = invitePhone.trimmingCharacters(in: .whitespaces)
        let name = inviteName.trimmingCharacters(in: .whitespaces)
        busy = true
        Task {
            let problem = await workspaces.invite(phone: phone, name: name.isEmpty ? nil : name, role: inviteRole)
            busy = false
            message = problem
            if problem == nil {
                invitePhone = "+91 "
                inviteName = ""
                inviteRole = "member"
            }
        }
    }

    /// Runs a change and shows what went wrong, if anything.
    private func run(_ work: @escaping () async -> String?) {
        Task {
            message = await work()
        }
    }
}
