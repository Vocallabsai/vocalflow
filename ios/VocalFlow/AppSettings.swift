import Foundation
import Combine

/// The app's settings, in App Group `UserDefaults` (standard defaults if the group isn't
/// provisioned — e.g. signing hiccups on a personal team). Key names match the Mac's
/// `AppState.DefaultsKey`. The sign-in session is not here: it lives in the Keychain
/// (`AccountManager`). Users enter no API keys — speech-to-text and AI go through AgentPanda's server.
@MainActor
final class AppSettings: ObservableObject {
    nonisolated static var defaults: UserDefaults {
        UserDefaults(suiteName: SharedTranscript.appGroupID) ?? .standard
    }

    private enum Key {
        static let correctionModeEnabled    = "correction_mode_enabled"
        static let grammarCorrectionEnabled = "grammar_correction_enabled"
        static let codeMixEnabled           = "code_mix_enabled"
        static let selectedCodeMix          = "selected_code_mix"
        static let targetLanguageEnabled    = "target_language_enabled"
        static let selectedTargetLanguage   = "selected_target_language"
        static let customSystemPrompt       = "custom_system_prompt"
        static let focusWords               = "focus_words"
        static let favoriteFocusWords       = "favorite_focus_words"
        static let syncNotesToAccount       = "sync_notes_to_account"
        static let onboardingCompleted      = "onboarding_completed"
        /// The spike's pasted Deepgram key: no longer used, removed at launch.
        static let legacyDeepgramKey        = "deepgram_api_key"
    }

    private let defaults: UserDefaults

    // MARK: AI Polish (runs on AgentPanda's server)
    @Published var correctionModeEnabled: Bool { didSet { defaults.set(correctionModeEnabled, forKey: Key.correctionModeEnabled) } }
    @Published var grammarCorrectionEnabled: Bool { didSet { defaults.set(grammarCorrectionEnabled, forKey: Key.grammarCorrectionEnabled) } }
    @Published var codeMixEnabled: Bool { didSet { defaults.set(codeMixEnabled, forKey: Key.codeMixEnabled) } }
    @Published var selectedCodeMix: String { didSet { defaults.set(selectedCodeMix, forKey: Key.selectedCodeMix) } }
    @Published var targetLanguageEnabled: Bool { didSet { defaults.set(targetLanguageEnabled, forKey: Key.targetLanguageEnabled) } }
    @Published var selectedTargetLanguage: String { didSet { defaults.set(selectedTargetLanguage, forKey: Key.selectedTargetLanguage) } }
    /// Free-form instructions prepended to the polish prompt. Empty = off.
    @Published var customSystemPrompt: String { didSet { defaults.set(customSystemPrompt, forKey: Key.customSystemPrompt) } }

    // MARK: Dictionary
    /// Newline-separated "word" or "trigger : replacement" lines (`FocusWordsDictionary`).
    @Published var focusWords: String { didSet { defaults.set(focusWords, forKey: Key.focusWords) } }
    /// Lowercased keys pinned to the top of the Dictionary list (no effect on recognition).
    @Published var favoriteFocusWords: Set<String> { didSet { defaults.set(Array(favoriteFocusWords), forKey: Key.favoriteFocusWords) } }

    // MARK: Meetings + setup
    /// Send meetings' AI notes to the signed-in account (`karlo_panda_notes`).
    @Published var syncNotesToAccount: Bool { didSet { defaults.set(syncNotesToAccount, forKey: Key.syncNotesToAccount) } }
    /// The first-run setup (sign in, microphone, keyboard) is done.
    @Published var onboardingCompleted: Bool { didSet { defaults.set(onboardingCompleted, forKey: Key.onboardingCompleted) } }

    init(defaults: UserDefaults = AppSettings.defaults) {
        self.defaults = defaults
        func flag(_ key: String, default value: Bool) -> Bool {
            defaults.object(forKey: key) as? Bool ?? value
        }
        correctionModeEnabled = flag(Key.correctionModeEnabled, default: false)
        grammarCorrectionEnabled = flag(Key.grammarCorrectionEnabled, default: false)
        codeMixEnabled = flag(Key.codeMixEnabled, default: false)
        selectedCodeMix = defaults.string(forKey: Key.selectedCodeMix) ?? ""
        targetLanguageEnabled = flag(Key.targetLanguageEnabled, default: false)
        selectedTargetLanguage = defaults.string(forKey: Key.selectedTargetLanguage) ?? "English"
        customSystemPrompt = defaults.string(forKey: Key.customSystemPrompt) ?? ""
        focusWords = defaults.string(forKey: Key.focusWords) ?? ""
        favoriteFocusWords = Set(defaults.stringArray(forKey: Key.favoriteFocusWords) ?? [])
        syncNotesToAccount = flag(Key.syncNotesToAccount, default: true)
        onboardingCompleted = flag(Key.onboardingCompleted, default: false)
        defaults.removeObject(forKey: Key.legacyDeepgramKey)
    }

    /// What AI Polish should do with a dictation (nothing when every step is off).
    var polishOptions: LLMProcessingOptions {
        LLMProcessingOptions(
            codeMix: codeMixEnabled && !selectedCodeMix.isEmpty ? selectedCodeMix : nil,
            fixSpelling: correctionModeEnabled,
            fixGrammar: grammarCorrectionEnabled,
            targetLanguage: targetLanguageEnabled && !selectedTargetLanguage.isEmpty ? selectedTargetLanguage : nil,
            customPrompt: customSystemPrompt
        )
    }

    /// Dictionary keys, fed to Deepgram as keyterms.
    var focusWordTerms: [String] { FocusWordsDictionary.keys(focusWords) }

    // Same choices as the Mac's AI Polish settings.
    static let codeMixOptions: [(name: String, description: String)] = [
        ("Hinglish",     "Hindi + English"),
        ("Tanglish",     "Tamil + English"),
        ("Benglish",     "Bengali + English"),
        ("Kanglish",     "Kannada + English"),
        ("Tenglish",     "Telugu + English"),
        ("Minglish",     "Marathi + English"),
        ("Punglish",     "Punjabi + English"),
        ("Spanglish",    "Spanish + English"),
        ("Franglais",    "French + English"),
        ("Portuñol",     "Portuguese + Spanish"),
        ("Chinglish",    "Chinese + English"),
        ("Japlish",      "Japanese + English"),
        ("Konglish",     "Korean + English"),
        ("Arabizi",      "Arabic + English"),
        ("Sheng",        "Swahili + English"),
        ("Camfranglais", "French + English + local languages"),
    ]
    static let targetLanguages: [String] = [
        "English", "Hindi", "Spanish", "French", "German",
        "Portuguese", "Japanese", "Korean", "Arabic", "Bengali",
        "Tamil", "Telugu", "Kannada", "Marathi", "Punjabi",
        "Russian", "Chinese (Simplified)", "Italian", "Dutch", "Swahili",
    ]
}
