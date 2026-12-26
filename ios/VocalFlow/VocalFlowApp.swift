import Combine
import SwiftUI

/// AgentPanda for iOS: the container app for the AgentPanda keyboard, and the actual recorder (iOS forbids
/// mic capture inside keyboard extensions — see `DictationController`). Also the meeting-notes
/// recorder and the home for sign-in, AI Polish and the Dictionary.
@main
struct VocalFlowApp: App {
    @StateObject private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView(app: app,
                     dictation: app.dictation,
                     account: app.account,
                     settings: app.settings)
                .onOpenURL { url in
                    // vocalflow://dictate?host=<bundle id> — the keyboard asking us to record.
                    guard url.scheme?.lowercased() == "vocalflow" else { return }
                    let host = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                        .queryItems?.first(where: { $0.name == "host" })?.value
                    app.dictation.begin(returnToHost: host)
                }
        }
    }
}

/// The composition root (the Mac's `AppDelegate`): builds every service once and wires them up.
@MainActor
final class AppModel: ObservableObject {
    let settings: AppSettings
    let account: AccountManager
    let dictation: DictationController
    let store: NotesStore
    let recorder: MeetingRecorder
    let notesSync: PandaNotesSync
    private var cancellables: Set<AnyCancellable> = []

    init() {
        let settings = AppSettings()
        let account = AccountManager()
        self.settings = settings
        self.account = account

        // Speech-to-text and AI go through AgentPanda's server, signed with the account's login token.
        PandaBackend.shared.configure(token: { [weak account] in await account?.freshToken() })
        PandaBackend.shared.setSignedIn(account.isSignedIn)
        account.$session
            .sink { PandaBackend.shared.setSignedIn($0 != nil) }
            .store(in: &cancellables)

        let dictation = DictationController(settings: settings, account: account)
        self.dictation = dictation

        // Meeting notes: stored only on this iPhone (SQLite in Application Support).
        let store = NotesStore()
        self.store = store
        Task { await store.refresh() }
        let recorder = MeetingRecorder(account: account, settings: settings, store: store)
        // A meeting takes the microphone: dictation lets go of its hot mic, and while the meeting
        // records the keyboard is told "AgentPanda is recording a meeting".
        recorder.onWillStart = { [weak dictation] in dictation?.releaseMicForMeeting() }
        dictation.isMeetingRecording = { [weak recorder] in (recorder?.state ?? .idle) != .idle }
        self.recorder = recorder
        // Signed out (or the session ended) mid-meeting: Home and its Stop button go away, so
        // stop and save the recording here (no AI notes without an account).
        account.$session
            .dropFirst()
            .filter { $0 == nil }
            .sink { [weak recorder] _ in Task { await recorder?.stop() } }
            .store(in: &cancellables)

        // Meetings' AI notes → the account's karlo_panda_notes (Oplo reads them; its team owns the table).
        let notesSync = PandaNotesSync(account: account,
                                      isEnabled: { [weak settings] in settings?.syncNotesToAccount ?? false },
                                      loadNote: { [weak store] id in store?.note(id: id) })
        store.onNoteSaved = { [weak notesSync] note in notesSync?.noteSaved(note) }
        store.onNotesDeleted = { [weak notesSync] ids in notesSync?.notesDeleted(ids) }
        self.notesSync = notesSync
        Task { await notesSync.flush() } // anything left from last time
    }
}

/// Dictation in front → its screen; not signed in or not set up → onboarding; else Home.
struct RootView: View {
    let app: AppModel
    @ObservedObject var dictation: DictationController
    @ObservedObject var account: AccountManager
    @ObservedObject var settings: AppSettings

    var body: some View {
        Group {
            if dictation.isActive {
                DictationView(controller: dictation)
            } else if !account.isSignedIn || !settings.onboardingCompleted {
                OnboardingView(account: account, settings: settings)
            } else {
                HomeView(app: app)
            }
        }
        .vlScreen()
    }
}
