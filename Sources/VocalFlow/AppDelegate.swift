import AppKit
import Combine
import UserNotifications

class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuBarController: MenuBarController?
    private var appState: AppState?
    private var hotkeyManager: HotkeyManager?
    private var permissionsManager: PermissionsManager?
    private var updaterManager: UpdaterManager?
    private var notesStore: NotesStore?
    private var meetingRecorder: MeetingRecorder?
    private var calendarService: CalendarService?
    private var meetingNotifier: MeetingNotifier?
    private var mainWindowController: MainWindowController?
    private var accountManager: AccountManager?
    private var notesSync: PandaNotesSync?
    private var cancellables: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let state = AppState()
        self.appState = state
        // Start Sparkle early so its scheduled background check can run.
        let updater = UpdaterManager()
        self.updaterManager = updater
        let menuBar = MenuBarController(appState: state, updater: updater)
        self.menuBarController = menuBar
        self.permissionsManager = PermissionsManager()
        self.hotkeyManager = HotkeyManager(appState: state)

        // Meeting notes: stored only on this Mac (SQLite in Application Support).
        let store = NotesStore()
        // Load at launch, not when the window first renders.
        Task { await store.refresh() }
        // The AgentPanda browser extension's link (Google Meet speaker names), on this Mac only.
        let meetBridge = MeetExtensionBridge.shared
        meetBridge.start()
        // Names from the Zoom and Teams apps' own windows, while a meeting is recorded.
        let callReader = DesktopCallReader { meetBridge.handleDesktop($0) }
        let recorder = MeetingRecorder(appState: state, store: store, meet: meetBridge)
        recorder.$state
            .map { $0 == .recording }
            .removeDuplicates()
            .sink { recording in
                meetBridge.setRecording(recording)
                callReader.setRecording(recording)
            }
            .store(in: &cancellables)
        let calendar = CalendarService(appState: state)
        // Optional phone sign-in (Subspace accounts, like JetMail). A blank Profile name is
        // filled in from the account's name.
        let account = AccountManager()
        account.onNameLoaded = { [weak state] name in
            guard let state, state.profileName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            state.profileName = name
        }
        self.accountManager = account
        // Speech-to-text and AI go through AgentPanda's server, signed with the account's login token.
        PandaBackend.shared.configure(token: { [weak account] in await account?.freshToken() })
        PandaBackend.shared.setSignedIn(account.isSignedIn)
        account.$session
            .sink { PandaBackend.shared.setSignedIn($0 != nil) }
            .store(in: &cancellables)
        // Dictating while signed out: show the window, which is on the landing / sign-in page.
        NotificationCenter.default.publisher(for: PandaBackend.signInNeeded)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.mainWindowController?.show() }
            .store(in: &cancellables)
        // A payment ended while the customer was in the browser: back to the Billing page. If macOS
        // keeps the app behind the browser, a notification says how it went.
        NotificationCenter.default.publisher(for: BillingStore.paymentFinished)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                MainActor.assumeIsolated {
                    self?.mainWindowController?.showSettings(.billing)
                    if !NSApp.isActive {
                        Self.notifyPayment(paid: note.userInfo?["paid"] as? Bool ?? false,
                                           plan: BillingStore.shared.tier)
                    }
                }
            }
            .store(in: &cancellables)
        // Meetings' AI notes → the account's karlo_panda_notes (Oplo reads them; its team owns the table).
        // Each dictation's time, for the sidebar's "of 12h today" meter (the server's daily cap).
        state.deepgramService.onStreamEnded = { seconds in
            Task { @MainActor in UsageMeter.shared.add(seconds) }
        }
        let notesSync = PandaNotesSync(account: account,
                                      isEnabled: { [weak state] in state?.syncNotesToAccount ?? false },
                                      loadNote: { [weak store] id in store?.note(id: id) },
                                      loadTranscript: { [weak store] id in await store?.fetchSegments(noteID: id) ?? [] },
                                      myName: { [weak state] in state?.profileName ?? "" })
        store.onNoteSaved = { [weak notesSync] note in notesSync?.noteSaved(note) }
        store.onNotesDeleted = { [weak notesSync] ids in notesSync?.notesDeleted(ids) }
        self.notesSync = notesSync
        Task { await notesSync.flush() } // anything left from last time
        let mainWindow = MainWindowController(appState: state, store: store, recorder: recorder,
                                              calendar: calendar, updater: updater, account: account)
        let notifier = MeetingNotifier(appState: state, calendar: calendar, recorder: recorder)
        notifier.onTakeNotes = { [weak mainWindow] eventID, title in
            mainWindow?.startNotes(calendarEventID: eventID, title: title)
        }
        // Google Meet in the browser: offer notes when a call starts, and let the extension's
        // popup start or stop them.
        meetBridge.onMeetingJoined = { [weak notifier] code, title, source in
            notifier?.meetCallJoined(code: code, title: title, source: source)
        }
        meetBridge.onCommand = { [weak mainWindow, weak recorder, weak meetBridge] action in
            switch action {
            case "start": mainWindow?.startNotesFromBrowser(meetTitle: meetBridge?.meetingTitle)
            case "stop":
                if recorder?.isRecording == true { Task { await recorder?.stop() } }
            default: break
            }
        }
        mainWindow.notifier = notifier
        self.notesStore = store
        self.meetingRecorder = recorder
        self.calendarService = calendar
        self.meetingNotifier = notifier
        self.mainWindowController = mainWindow
        menuBar.onOpenMainWindow = { [weak mainWindow] in mainWindow?.show() }
        menuBar.onToggleMeeting = { [weak mainWindow] in mainWindow?.toggleMeeting() }
        // Settings open inside the notes window — there's no separate settings window.
        menuBar.onOpenSettings = { [weak mainWindow] in mainWindow?.showSettings() }
        MainMenuBuilder.install(target: self,
                                newNote: #selector(newNote),
                                toggleMeeting: #selector(toggleMeeting),
                                openMainWindow: #selector(openMainWindow),
                                openSettings: #selector(openSettings))

        let startListening: () -> Void = { [weak self] in
            guard let self else { return }
            self.hotkeyManager?.startListening()
        }

        // Setup in the main window (Accessibility granted) starts the hotkey; harmless to repeat.
        mainWindow.onPermissionsReady = { [weak notifier] in
            startListening()
            notifier?.requestAuthorizationIfNeeded()
        }

        if !account.isSignedIn || !state.onboardingCompleted {
            // Not set up yet: the main window opens on the landing page, then walks through sign-in,
            // Microphone + Accessibility (asked in context) and a practice run.
            DispatchQueue.main.async { mainWindow.show() }
        } else {
            // Returning user: quiet permission check, then start listening, and open
            // the notes window (unless turned off in Preferences).
            permissionsManager?.requestPermissionsIfNeeded(completion: startListening)
            if state.openNotesAtLaunch {
                DispatchQueue.main.async { mainWindow.show() }
            }
            notifier.requestAuthorizationIfNeeded()
        }
    }

    /// `agentpanda://billing/return?payment=<id>`, which the payment return page opens once checkout
    /// is done in the browser: show Billing and check the payment now.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            let link = BillingLink.checkoutReturn(url)
            guard link.matches else { continue }
            MainActor.assumeIsolated {
                mainWindowController?.showSettings(.billing)
                BillingStore.shared.checkoutReturned(paymentID: link.paymentID)
            }
        }
    }

    /// `plan`: the plan in force once the payment was checked (the store refreshes before it posts).
    private static func notifyPayment(paid: Bool, plan: PlanTier) {
        let content = UNMutableNotificationContent()
        content.title = paid ? "You're on AgentPanda \(plan == .basic ? "Business" : plan.name)"
                             : "The payment didn't go through"
        content.body = paid ? "Your GST invoice comes by email." : "Open AgentPanda to try again."
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "billing-\(UUID().uuidString)", content: content, trigger: nil))
    }

    /// Clicking the Dock icon (only present while the notes window is open) or
    /// re-launching the app brings the notes window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        mainWindowController?.show()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Don't lose the tail of a meeting transcript on ⌘Q.
        guard let recorder = meetingRecorder, recorder.state != .idle else { return .terminateNow }
        Task { @MainActor in
            await recorder.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    // MARK: - Main menu actions

    @MainActor @objc private func newNote() { mainWindowController?.newNote() }
    @MainActor @objc private func toggleMeeting() { mainWindowController?.toggleMeeting() }
    @MainActor @objc private func openMainWindow() { mainWindowController?.show() }
    @MainActor @objc private func openSettings() { mainWindowController?.showSettings() }
}
