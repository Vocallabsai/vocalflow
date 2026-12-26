import Foundation
import Combine
import AppKit
import Security

private enum DefaultsKey: String {
    case selectedModel           = "selected_model"
    case selectedLanguage        = "selected_language"
    case languageHints           = "language_hints"
    case selectedHotkey          = "selected_hotkey"
    case correctionModeEnabled   = "correction_mode_enabled"
    case grammarCorrectionEnabled = "grammar_correction_enabled"
    case codeMixEnabled          = "code_mix_enabled"
    case selectedCodeMix         = "selected_code_mix"
    case targetLanguageEnabled   = "target_language_enabled"
    case selectedTargetLanguage  = "selected_target_language"
    case feedbackSoundName       = "feedback_sound_name"
    case favoriteFocusWords      = "favorite_focus_words"
    case selectedAudioDeviceUID  = "selected_audio_device_uid"
    case customSystemPrompt      = "custom_system_prompt"
    case focusWords              = "focus_words"
    // Preferences
    case onboardingCompleted     = "onboarding_completed"
    case syncNotesToAccount      = "sync_notes_to_account"
    case openNotesAtLaunch       = "open_notes_at_launch"
    case autoGenerateNotes       = "auto_generate_notes"
    case captureSystemAudio      = "capture_system_audio"
    // Profile (context for AI notes + chat)
    case profileName             = "profile_name"
    case profileJobTitle         = "profile_job_title"
    case profileCompany          = "profile_company"
    case profileCompanyAbout     = "profile_company_about"
    // Calendar
    case showUpcomingMeetings    = "show_upcoming_meetings"
    case calendarDisconnected    = "calendar_disconnected"
    case showEventsWithoutPeople = "show_events_without_participants"
    case hiddenCalendarIDs       = "hidden_calendar_ids"
    // Notifications
    case notifyScheduledMeetings = "notify_scheduled_meetings"
    case notifyDetectedMeetings  = "notify_detected_meetings"
    case detectionMutedApps      = "detection_muted_bundle_ids"
}

private extension UserDefaults {
    func string(forKey key: DefaultsKey) -> String? { string(forKey: key.rawValue) }
    func bool(forKey key: DefaultsKey) -> Bool     { bool(forKey: key.rawValue) }
    func set(_ value: Any?, forKey key: DefaultsKey) { set(value, forKey: key.rawValue) }
}

enum RecordingState {
    case idle
    case recording
    case transcribing
    case error(String)
}

struct TranscriptEntry: Identifiable, Equatable {
    let id = UUID()
    let timestamp: Date
    let raw: String
    let processed: String?

    /// What was actually typed into the focused app.
    var typed: String { processed ?? raw }

    /// True iff an LLM step ran and changed the text. Drives the "Copy raw"
    /// alternate menu item — there's nothing to compare against otherwise.
    var hasLLMProcessing: Bool {
        guard let processed else { return false }
        return processed != raw
    }
}

enum HotkeyOption: String, CaseIterable, Identifiable {
    case rightOption  = "right_option"
    case leftOption   = "left_option"
    case rightCommand = "right_command"
    case leftCommand  = "left_command"
    case fn           = "fn"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .rightOption:  return "Right Option (⌥)"
        case .leftOption:   return "Left Option (⌥)"
        case .rightCommand: return "Right Command (⌘)"
        case .leftCommand:  return "Left Command (⌘)"
        case .fn:           return "Fn (Globe)"
        }
    }

    var keyCode: UInt16 {
        switch self {
        case .rightOption:  return 61
        case .leftOption:   return 58
        case .rightCommand: return 54
        case .leftCommand:  return 55
        case .fn:           return 63
        }
    }

    var modifierFlag: NSEvent.ModifierFlags {
        switch self {
        case .rightOption, .leftOption:   return .option
        case .rightCommand, .leftCommand: return .command
        case .fn:                         return .function
        }
    }
}

class AppState: ObservableObject {
    @Published var recordingState: RecordingState = .idle
    @Published var lastTranscript: String = ""
    /// Running transcript shown in the recording overlay while capture is active.
    /// Updated from Deepgram interim + final results; cleared on each new session.
    @Published var liveTranscript: String = ""
    @Published var availableModels: [DeepgramModel] = []

    /// Newest first. Capped at `transcriptHistoryLimit`.
    @Published var transcriptHistory: [TranscriptEntry] = []
    private let transcriptHistoryLimit = 20

    func recordTranscript(raw: String, processed: String?) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let entry = TranscriptEntry(timestamp: Date(), raw: raw, processed: processed)
            self.transcriptHistory.insert(entry, at: 0)
            if self.transcriptHistory.count > self.transcriptHistoryLimit {
                self.transcriptHistory.removeLast(self.transcriptHistory.count - self.transcriptHistoryLimit)
            }
        }
    }

    func clearTranscriptHistory() {
        DispatchQueue.main.async { [weak self] in
            self?.transcriptHistory.removeAll()
        }
    }

    /// Short user-facing message that auto-clears after a few seconds. Drives the
    /// menu-bar warning icon flash and tooltip.
    @Published var transientError: String? = nil
    private var transientErrorClearWorkItem: DispatchWorkItem?

    /// Surface a non-fatal error to the user. Logs it and triggers a 4s flash.
    func reportError(_ message: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.transientError = message
            self.transientErrorClearWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.transientError = nil
            }
            self.transientErrorClearWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
        }
    }

    @Published var selectedModel: String {
        didSet { UserDefaults.standard.set(selectedModel, forKey: .selectedModel) }
    }

    @Published var selectedLanguage: String {
        didSet { UserDefaults.standard.set(selectedLanguage, forKey: .selectedLanguage) }
    }

    /// With "multi": the languages the user speaks, sent to Deepgram as hints so Hindi/Hinglish
    /// isn't heard as Telugu or Kannada. English + Hindi unless changed.
    @Published var languageHints: [String] {
        didSet { UserDefaults.standard.set(languageHints, forKey: .languageHints) }
    }

    /// Languages Nova-3 "multi" codeswitches between, the safe set for `language_hint`.
    static let hintableLanguages: [(code: String, name: String)] = [
        ("en", "English"), ("hi", "Hindi"), ("es", "Spanish"), ("fr", "French"), ("de", "German"),
        ("pt", "Portuguese"), ("it", "Italian"), ("nl", "Dutch"), ("ru", "Russian"), ("ja", "Japanese"),
    ]

    @Published var selectedHotkey: HotkeyOption {
        didSet { UserDefaults.standard.set(selectedHotkey.rawValue, forKey: .selectedHotkey) }
    }


    @Published var correctionModeEnabled: Bool {
        didSet { UserDefaults.standard.set(correctionModeEnabled, forKey: .correctionModeEnabled) }
    }

    @Published var grammarCorrectionEnabled: Bool {
        didSet { UserDefaults.standard.set(grammarCorrectionEnabled, forKey: .grammarCorrectionEnabled) }
    }

    @Published var codeMixEnabled: Bool {
        didSet { UserDefaults.standard.set(codeMixEnabled, forKey: .codeMixEnabled) }
    }

    @Published var selectedCodeMix: String {
        didSet { UserDefaults.standard.set(selectedCodeMix, forKey: .selectedCodeMix) }
    }

    @Published var targetLanguageEnabled: Bool {
        didSet { UserDefaults.standard.set(targetLanguageEnabled, forKey: .targetLanguageEnabled) }
    }

    @Published var selectedTargetLanguage: String {
        didSet { UserDefaults.standard.set(selectedTargetLanguage, forKey: .selectedTargetLanguage) }
    }

    /// System sound played on record start/stop. Empty string = muted.
    @Published var feedbackSoundName: String {
        didSet { UserDefaults.standard.set(feedbackSoundName, forKey: .feedbackSoundName) }
    }

    /// Free-form text prepended to the LLM system prompt — lets users bias output
    /// (tone, terminology, glossary). Empty = disabled.
    @Published var customSystemPrompt: String {
        didSet { UserDefaults.standard.set(customSystemPrompt, forKey: .customSystemPrompt) }
    }

    /// Focus-words dictionary — newline/comma-separated terms (names, emails, jargon) whose exact
    /// spelling matters. Fed to Deepgram as keyterms (Nova-3 only) and to the LLM as a glossary.
    /// Empty = disabled.
    @Published var focusWords: String {
        didSet { UserDefaults.standard.set(focusWords, forKey: .focusWords) }
    }

    /// Parsed, de-duplicated focus-word trigger keys. Drives the Deepgram keyterm query.
    var focusWordTerms: [String] { FocusWordsDictionary.keys(focusWords) }

    /// Lowercased trigger keys the user starred in the Dictionary tab. Purely
    /// organizational (pinned to the top of the list) — no recognition effect.
    @Published var favoriteFocusWords: Set<String> {
        didSet { UserDefaults.standard.set(Array(favoriteFocusWords), forKey: .favoriteFocusWords) }
    }

    /// AVCaptureDevice.uniqueID of the chosen mic. Empty string = system default.
    @Published var selectedAudioDeviceUID: String {
        didSet { UserDefaults.standard.set(selectedAudioDeviceUID, forKey: .selectedAudioDeviceUID) }
    }

    /// Populated from `refreshAudioDevices()`. Not persisted — devices come and go.
    @Published var availableAudioDevices: [AudioInputDevice] = []

    // MARK: - Meeting notes

    /// True while a meeting is being recorded. Dictation checks this so it doesn't
    /// mute system audio (the other people on the call) mid-meeting.
    @Published var isMeetingActive = false

    /// AI runs on AgentPanda's server for any signed-in user (no keys or models to set up).
    var isLLMConfigured: Bool { PandaBackend.shared.isSignedIn }

    // MARK: - Preferences (meeting notes)

    /// Send meetings' AI notes to the signed-in account (`karlo_panda_notes`, read by Oplo's MCP).
    @Published var syncNotesToAccount: Bool {
        didSet { UserDefaults.standard.set(syncNotesToAccount, forKey: .syncNotesToAccount) }
    }
    /// The main window's first-run setup (sign in, key, permissions, practice) is done.
    @Published var onboardingCompleted: Bool {
        didSet { UserDefaults.standard.set(onboardingCompleted, forKey: .onboardingCompleted) }
    }
    @Published var openNotesAtLaunch: Bool {
        didSet { UserDefaults.standard.set(openNotesAtLaunch, forKey: .openNotesAtLaunch) }
    }
    /// Write AI notes automatically when a meeting stops.
    @Published var autoGenerateNotes: Bool {
        didSet { UserDefaults.standard.set(autoGenerateNotes, forKey: .autoGenerateNotes) }
    }
    /// Transcribe the other participants (system audio). Off = mic only.
    @Published var captureSystemAudio: Bool {
        didSet { UserDefaults.standard.set(captureSystemAudio, forKey: .captureSystemAudio) }
    }

    // MARK: - Profile

    @Published var profileName: String {
        didSet { UserDefaults.standard.set(profileName, forKey: .profileName) }
    }
    @Published var profileJobTitle: String {
        didSet { UserDefaults.standard.set(profileJobTitle, forKey: .profileJobTitle) }
    }
    @Published var profileCompany: String {
        didSet { UserDefaults.standard.set(profileCompany, forKey: .profileCompany) }
    }
    @Published var profileCompanyAbout: String {
        didSet { UserDefaults.standard.set(profileCompanyAbout, forKey: .profileCompanyAbout) }
    }

    var userProfile: UserProfile {
        UserProfile(name: profileName, jobTitle: profileJobTitle,
                    company: profileCompany, companyAbout: profileCompanyAbout)
    }

    // MARK: - Calendar

    @Published var showUpcomingMeetings: Bool {
        didSet { UserDefaults.standard.set(showUpcomingMeetings, forKey: .showUpcomingMeetings) }
    }
    /// The user disconnected their calendar in Settings: Panda reads no events (even if macOS still
    /// allows it) until they connect again.
    @Published var calendarDisconnected: Bool {
        didSet { UserDefaults.standard.set(calendarDisconnected, forKey: .calendarDisconnected) }
    }
    /// Include events with no attendees and no video link in "Coming up".
    @Published var showEventsWithoutParticipants: Bool {
        didSet { UserDefaults.standard.set(showEventsWithoutParticipants, forKey: .showEventsWithoutPeople) }
    }
    @Published var hiddenCalendarIDs: Set<String> {
        didSet { UserDefaults.standard.set(Array(hiddenCalendarIDs), forKey: .hiddenCalendarIDs) }
    }

    // MARK: - Notifications

    @Published var notifyScheduledMeetings: Bool {
        didSet { UserDefaults.standard.set(notifyScheduledMeetings, forKey: .notifyScheduledMeetings) }
    }
    @Published var notifyDetectedMeetings: Bool {
        didSet { UserDefaults.standard.set(notifyDetectedMeetings, forKey: .notifyDetectedMeetings) }
    }
    /// Bundle IDs of apps whose calls shouldn't trigger "meeting detected".
    @Published var detectionMutedApps: Set<String> {
        didSet { UserDefaults.standard.set(Array(detectionMutedApps), forKey: .detectionMutedApps) }
    }

    func refreshAudioDevices() {
        let devices = AudioEngine.availableInputDevices()
        DispatchQueue.main.async { [weak self] in
            self?.availableAudioDevices = devices
        }
    }

    let audioEngine: AudioEngine = AudioEngine()
    let deepgramService: DeepgramService
    let llmService: LLMService = LLMService()
    let textInjector: TextInjector = TextInjector()
    /// Watches for the user typing over a word VocalFlow just injected, and learns
    /// the corrected spelling into the focus-words dictionary.
    let typeOverWatcher: TypeOverWatcher = TypeOverWatcher()
    let audioMuter: SystemAudioMuter = SystemAudioMuter()

    init() {
        self.deepgramService = DeepgramService()

        let storedModel = UserDefaults.standard.string(forKey: .selectedModel) ?? "nova-3-general"
        self.selectedModel = storedModel

        let storedLanguage = UserDefaults.standard.string(forKey: .selectedLanguage) ?? "en-US"
        self.selectedLanguage = storedLanguage
        let validHints = Set(Self.hintableLanguages.map(\.code))
        self.languageHints = (UserDefaults.standard.stringArray(forKey: DefaultsKey.languageHints.rawValue) ?? ["en", "hi"])
            .filter { validHints.contains($0) }

        let storedHotkey = UserDefaults.standard.string(forKey: .selectedHotkey) ?? ""
        self.selectedHotkey = HotkeyOption(rawValue: storedHotkey) ?? .rightOption


        self.correctionModeEnabled = UserDefaults.standard.bool(forKey: .correctionModeEnabled)
        self.grammarCorrectionEnabled = UserDefaults.standard.bool(forKey: .grammarCorrectionEnabled)
        self.codeMixEnabled = UserDefaults.standard.bool(forKey: .codeMixEnabled)
        self.selectedCodeMix = UserDefaults.standard.string(forKey: .selectedCodeMix) ?? ""
        self.targetLanguageEnabled = UserDefaults.standard.bool(forKey: .targetLanguageEnabled)

        // Migration: code-mix styles used to live in the target-language picker.
        // They now belong only to the Code-Mix Input toggle.
        let storedTarget = UserDefaults.standard.string(forKey: .selectedTargetLanguage) ?? "English"
        let codeMixStyles: Set<String> = [
            "Hinglish", "Tanglish", "Benglish", "Kanglish", "Tenglish",
            "Minglish", "Punglish", "Spanglish", "Franglais", "Portuñol",
            "Chinglish", "Japlish", "Konglish", "Arabizi", "Sheng", "Camfranglais"
        ]
        self.selectedTargetLanguage = codeMixStyles.contains(storedTarget) ? "English" : storedTarget

        self.feedbackSoundName = UserDefaults.standard.string(forKey: .feedbackSoundName) ?? "Tink"
        self.customSystemPrompt = UserDefaults.standard.string(forKey: .customSystemPrompt) ?? ""
        self.focusWords = UserDefaults.standard.string(forKey: .focusWords) ?? ""
        self.favoriteFocusWords = Set(
            UserDefaults.standard.stringArray(forKey: DefaultsKey.favoriteFocusWords.rawValue) ?? []
        )
        self.selectedAudioDeviceUID = UserDefaults.standard.string(forKey: .selectedAudioDeviceUID) ?? ""

        let defaults = UserDefaults.standard
        func flag(_ key: DefaultsKey, default value: Bool) -> Bool {
            defaults.object(forKey: key.rawValue) as? Bool ?? value
        }
        self.openNotesAtLaunch = flag(.openNotesAtLaunch, default: true)
        self.onboardingCompleted = flag(.onboardingCompleted, default: false)
        self.syncNotesToAccount = flag(.syncNotesToAccount, default: true)
        self.autoGenerateNotes = flag(.autoGenerateNotes, default: true)
        self.captureSystemAudio = flag(.captureSystemAudio, default: true)
        self.profileName = defaults.string(forKey: .profileName) ?? ""
        self.profileJobTitle = defaults.string(forKey: .profileJobTitle) ?? ""
        self.profileCompany = defaults.string(forKey: .profileCompany) ?? ""
        self.profileCompanyAbout = defaults.string(forKey: .profileCompanyAbout) ?? ""
        self.showUpcomingMeetings = flag(.showUpcomingMeetings, default: true)
        self.calendarDisconnected = flag(.calendarDisconnected, default: false)
        self.showEventsWithoutParticipants = flag(.showEventsWithoutPeople, default: false)
        self.hiddenCalendarIDs = Set(defaults.stringArray(forKey: DefaultsKey.hiddenCalendarIDs.rawValue) ?? [])
        self.notifyScheduledMeetings = flag(.notifyScheduledMeetings, default: true)
        self.notifyDetectedMeetings = flag(.notifyDetectedMeetings, default: true)
        self.detectionMutedApps = Set(defaults.stringArray(forKey: DefaultsKey.detectionMutedApps.rawValue) ?? [])

        self.deepgramService.onPartialTranscript = { [weak self] text in
            // Service already hops to the main queue.
            self?.liveTranscript = text
        }
        self.deepgramService.onConnectionError = { [weak self] message in
            self?.reportError(message)
        }

        self.typeOverWatcher.onCorrection = { [weak self] corrected, original in
            self?.learnWord(corrected, original: original)
        }
    }

    // MARK: - Keyword learning (type-over)

    /// Start watching the focused field for a correction of the text just injected.
    func noteInjection(_ text: String) {
        typeOverWatcher.watch(injected: text)
    }

    /// Auto-add a learned spelling to the focus-words dictionary (a spelling lock
    /// that biases Deepgram next time). `original` is the word that was typed and
    /// corrected away from: any existing bare focus word that's `original` or a close
    /// spelling-variant of it is removed first, so successive re-spellings of the same
    /// word collapse to just the latest rather than accumulating.
    ///
    /// Only single bare-word lines are ever removed — "trigger : replacement" entries
    /// and multi-word phrases are left untouched.
    func learnWord(_ word: String, original: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let term = word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { return }
            let originalLC = original.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

            var lines = self.focusWords.isEmpty ? [] : self.focusWords.components(separatedBy: "\n")
            if !originalLC.isEmpty {
                lines.removeAll { line in
                    let w = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !w.isEmpty,
                          !w.contains(":"), !w.contains(" "), !w.contains("\t"), // bare single word only
                          w.caseInsensitiveCompare(term) != .orderedSame          // never the word we're adding
                    else { return false }
                    let wLC = w.lowercased()
                    let dist = TypeOverDetector.levenshtein(wLC, originalLC)
                    return dist <= max(2, max(wLC.count, originalLC.count) / 3)
                }
            }
            let exists = lines.contains {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(term) == .orderedSame
            }
            if !exists { lines.append(term) }
            self.focusWords = lines.joined(separator: "\n")
        }
    }
}
