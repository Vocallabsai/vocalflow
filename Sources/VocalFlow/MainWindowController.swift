import AppKit
import SwiftUI

/// Navigation state for the main window, shared so the menu bar and keyboard
/// shortcuts can open notes / start meetings from outside the SwiftUI tree.
@MainActor
final class MainWindowRouter: ObservableObject {
    enum Route: Hashable {
        case home
        case myNotes
        case chat
        case folder(UUID)
        case settings(AppSettingsPage)
    }

    /// Going anywhere closes a teammate's note.
    @Published var route: Route = .home { didSet { openTeamNoteID = nil } }
    /// When set, the note editor is shown on top of `route`.
    @Published var openNoteID: UUID? { didSet { openTeamNoteID = nil } }
    /// When set, a teammate's note (read-only) is shown on top of `route`. Set it after `route`
    /// and `openNoteID`, which clear it.
    @Published var openTeamNoteID: UUID?
}

/// Owns the main "notes" window (Home, folders, note editor).
///
/// VocalFlow is a menu-bar (accessory) app; while this window is open it becomes a
/// regular app with a Dock icon and main menu, and drops back to accessory when the
/// window closes — dictation keeps running either way.
@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    let router = MainWindowRouter()
    private let appState: AppState
    private let store: NotesStore
    private let recorder: MeetingRecorder
    private let calendar: CalendarService
    private let updater: UpdaterManager
    private let account: AccountManager
    private let chat: NotesChatStore
    /// Set after init (the notifier needs the recorder, the window needs the notifier).
    var notifier: MeetingNotifier?
    /// Called when setup in this window gets Accessibility granted (starts the hotkey).
    var onPermissionsReady: (() -> Void)?
    private var window: NSWindow?

    init(appState: AppState, store: NotesStore, recorder: MeetingRecorder,
         calendar: CalendarService, updater: UpdaterManager, account: AccountManager) {
        self.appState = appState
        self.store = store
        self.recorder = recorder
        self.calendar = calendar
        self.updater = updater
        self.account = account
        self.chat = NotesChatStore(appState: appState, store: store)
        super.init()
    }

    /// Settings live inside this window (no separate settings window).
    func showSettings(_ page: AppSettingsPage = .preferences) {
        router.openNoteID = nil
        router.route = .settings(page)
        show()
    }

    /// Take notes for a calendar meeting (or a new untitled one): reuse the event's
    /// note if it exists, otherwise create it, then start recording.
    func startNotes(calendarEventID: String?, title: String?, bringToFront: Bool = true) {
        guard requireSignIn() else { return }
        Task {
            leaveSettings()
            let noteID: UUID
            if let eventID = calendarEventID,
               let existing = store.notes.first(where: { $0.calendarEventID == eventID }) {
                noteID = existing.id
            } else {
                var note = await store.createNote(title: title ?? Note.untitled, folderID: currentFolderID)
                if let eventID = calendarEventID {
                    note.calendarEventID = eventID
                    store.scheduleSave(note)
                }
                noteID = note.id
            }
            router.openNoteID = noteID
            if bringToFront { show() }
            if recorder.state == .idle { await recorder.start(noteID: noteID) }
        }
    }

    /// The extension's popup asked to start notes: for the calendar meeting going on, else a note
    /// named after the Meet call. Panda stays behind the browser, so the Meet tab stays in view.
    func startNotesFromBrowser(meetTitle: String?) {
        guard recorder.state == .idle else { return }
        let now = Date()
        let current = calendar.upcoming.first { $0.start.addingTimeInterval(-5 * 60) <= now && $0.end > now }
        startNotes(calendarEventID: current?.id, title: current?.title ?? meetTitle, bringToFront: false)
    }

    /// The dashboard is for signed-in, set-up users: otherwise show the welcome / setup flow.
    private func requireSignIn() -> Bool {
        if account.isSignedIn && appState.onboardingCompleted { return true }
        show()
        return false
    }

    private func leaveSettings() {
        if case .settings = router.route { router.route = .home }
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func show() {
        if window == nil { buildWindow() }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    // MARK: - Commands (menu bar, main menu)

    func newNote() {
        guard requireSignIn() else { return }
        Task {
            leaveSettings()
            let note = await store.createNote(folderID: currentFolderID)
            router.openNoteID = note.id
            show()
        }
    }

    /// Start recording into a fresh note, or stop the meeting in progress.
    func toggleMeeting() {
        if recorder.isRecording {
            Task { await recorder.stop() }
            return
        }
        guard recorder.state == .idle else { return }
        // If a calendar meeting is happening now, take notes for it.
        let now = Date()
        let current = calendar.upcoming.first { $0.start.addingTimeInterval(-5 * 60) <= now && $0.end > now }
        startNotes(calendarEventID: current?.id, title: current?.title)
    }

    private var currentFolderID: UUID? {
        if case .folder(let id) = router.route { return id }
        return nil
    }

    // MARK: - Window

    private func buildWindow() {
        let root = MainView(appState: appState, store: store, recorder: recorder,
                            router: router, chat: chat, calendar: calendar, updater: updater,
                            notifier: notifier, account: account,
                            onPermissionsReady: { [weak self] in self?.onPermissionsReady?() },
                            startEventNotes: { [weak self] meeting in
                                self?.startNotes(calendarEventID: meeting.id, title: meeting.title)
                            })
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1120, height: 740),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentView = NSHostingView(rootView: root)
        window.title = "AgentPanda"
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = NSColor(Color.vlWindowBg)
        window.minSize = NSSize(width: 860, height: 560)
        // Opened from the menu bar while in a full-screen app (e.g. a Meet call in
        // full-screen Chrome), the window should come to *that* Space instead of
        // silently appearing on the desktop Space.
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.setFrameAutosaveName("VocalFlowMainWindow")
        if !window.setFrameUsingName("VocalFlowMainWindow") { window.center() }
        window.delegate = self
        self.window = window
    }

    func windowWillClose(_ notification: Notification) {
        // Back to a pure menu-bar app; keep the window object for a fast reopen.
        NSApp.setActivationPolicy(.accessory)
    }
}

// MARK: - Main menu

enum MainMenuBuilder {
    /// Standard App / File / Edit / Window menus. Without an Edit menu, ⌘C/⌘V/⌘Z
    /// don't reach text fields at all, so this matters for the notes editor and Settings.
    static func install(target: AnyObject, newNote: Selector, toggleMeeting: Selector,
                        openMainWindow: Selector, openSettings: Selector) {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About AgentPanda",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(item("Settings…", openSettings, ",", target))
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide AgentPanda", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others",
                                         action: #selector(NSApplication.hideOtherApplications(_:)),
                                         keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit AgentPanda", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(submenu(appMenu, title: "AgentPanda"))

        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(item("New Note", newNote, "n", target))
        let meeting = item("Start / Stop Meeting", toggleMeeting, "r", target)
        meeting.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(meeting)
        fileMenu.addItem(item("Open AgentPanda", openMainWindow, "0", target))
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(submenu(fileMenu, title: "File"))

        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(submenu(editMenu, title: "Edit"))

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        main.addItem(submenu(windowMenu, title: "Window"))
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = main
    }

    private static func item(_ title: String, _ action: Selector, _ key: String, _ target: AnyObject) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target
        return item
    }

    private static func submenu(_ menu: NSMenu, title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        menu.title = title
        item.submenu = menu
        return item
    }
}
