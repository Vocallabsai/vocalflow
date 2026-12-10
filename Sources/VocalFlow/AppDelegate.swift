import AppKit

class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuBarController: MenuBarController?
    private var appState: AppState?
    private var hotkeyManager: HotkeyManager?
    private var permissionsManager: PermissionsManager?
    private var welcomeWindowController: WelcomeWindowController?
    private var updaterManager: UpdaterManager?
    private var notesStore: NotesStore?
    private var meetingRecorder: MeetingRecorder?
    private var calendarService: CalendarService?
    private var meetingNotifier: MeetingNotifier?
    private var meetingIndicator: MeetingIndicatorController?
    private var mainWindowController: MainWindowController?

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
        let recorder = MeetingRecorder(appState: state, store: store)
        let calendar = CalendarService(appState: state)
        let mainWindow = MainWindowController(appState: state, store: store, recorder: recorder,
                                              calendar: calendar, updater: updater)
        let notifier = MeetingNotifier(appState: state, calendar: calendar, recorder: recorder)
        notifier.onTakeNotes = { [weak mainWindow] eventID, title in
            mainWindow?.startNotes(calendarEventID: eventID, title: title)
        }
        mainWindow.notifier = notifier
        self.meetingIndicator = MeetingIndicatorController(appState: state, recorder: recorder,
                                                           onOpenNote: { [weak mainWindow] in mainWindow?.openActiveMeeting() })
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

        if WelcomeWindowController.shouldShow(deepgramKey: state.deepgramAPIKey) {
            // First run: the guided onboarding window requests Microphone + Accessibility
            // in context (not as cold prompts) and starts the hotkey once Accessibility is
            // granted — so a brand-new user sees a clear setup screen first, not bare alerts.
            // Meeting notifications are on by default; once setup is done, ask macOS
            // for permission so they actually show for brand-new users too.
            let welcome = WelcomeWindowController(
                appState: state,
                onOpenSettings: { [weak menuBar] in menuBar?.showSettings() },
                onReady: { [weak notifier] in
                    startListening()
                    notifier?.requestAuthorizationIfNeeded()
                }
            )
            self.welcomeWindowController = welcome
            DispatchQueue.main.async { welcome.show() }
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
