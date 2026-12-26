using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Windows;
using VocalFlow.Services;

namespace VocalFlow.Core;

/// <summary>
/// Central observable application state and the home of the shared services. Port of the macOS
/// AppState (ObservableObject -> INotifyPropertyChanged). Persisted preferences go through
/// SettingsStore; the sign-in session goes through CredentialStore (DPAPI). No API keys: speech-to-text
/// and AI run on AgentPanda's server for any signed-in user.
/// </summary>
public sealed class AppState : INotifyPropertyChanged
{
    // Persisted-preference keys (match the macOS DefaultsKey raw values).
    private static class Keys
    {
        public const string SelectedModel = "selected_model";
        public const string SelectedLanguage = "selected_language";
        public const string SelectedHotkey = "selected_hotkey";
        public const string CorrectionModeEnabled = "correction_mode_enabled";
        public const string GrammarCorrectionEnabled = "grammar_correction_enabled";
        public const string CodeMixEnabled = "code_mix_enabled";
        public const string SelectedCodeMix = "selected_code_mix";
        public const string TargetLanguageEnabled = "target_language_enabled";
        public const string SelectedTargetLanguage = "selected_target_language";
        public const string FeedbackSoundName = "feedback_sound_name";
        public const string SelectedAudioDeviceUid = "selected_audio_device_uid";
        public const string CustomSystemPrompt = "custom_system_prompt";
        public const string FocusWords = "focus_words";
        public const string FavoriteFocusWords = "favorite_focus_words";
        public const string AutoUpdateEnabled = "auto_update_enabled";
        // Setup + meeting notes (same keys as the macOS DefaultsKey)
        public const string OnboardingCompleted = "onboarding_completed";
        public const string SyncNotesToAccount = "sync_notes_to_account";
        public const string AutoGenerateNotes = "auto_generate_notes";
        public const string CaptureSystemAudio = "capture_system_audio";
        public const string ProfileName = "profile_name";
        public const string ProfileJobTitle = "profile_job_title";
        public const string ProfileCompany = "profile_company";
        public const string ProfileCompanyAbout = "profile_company_about";
    }

    // Shared services.
    public AudioEngine AudioEngine { get; } = new();
    public DeepgramService DeepgramService { get; } = new();
    public LlmService LlmService { get; } = new();
    public TextInjector TextInjector { get; } = new();
    /// <summary>Watches for the user typing over a word VocalFlow just injected, and learns the
    /// corrected spelling into the focus-words dictionary.</summary>
    public TypeOverWatcher TypeOverWatcher { get; } = new();
    public SystemAudioMuter AudioMuter { get; } = new();
    public SettingsStore Settings { get; } = new();
    public CredentialStore Credentials { get; } = new();

    private const int TranscriptHistoryLimit = 20;
    private int _errorGeneration;

    public AppState()
    {
        _selectedModel = Settings.GetString(Keys.SelectedModel) ?? "nova-3-general";
        _selectedLanguage = Settings.GetString(Keys.SelectedLanguage) ?? "en-US";
        _selectedHotkey = HotkeyOptionExtensions.FromRawValue(Settings.GetString(Keys.SelectedHotkey));

        _correctionModeEnabled = Settings.GetBool(Keys.CorrectionModeEnabled);
        _grammarCorrectionEnabled = Settings.GetBool(Keys.GrammarCorrectionEnabled);
        _codeMixEnabled = Settings.GetBool(Keys.CodeMixEnabled);
        _selectedCodeMix = Settings.GetString(Keys.SelectedCodeMix) ?? "";
        _targetLanguageEnabled = Settings.GetBool(Keys.TargetLanguageEnabled);

        // Migration: code-mix styles used to live in the target-language picker.
        var storedTarget = Settings.GetString(Keys.SelectedTargetLanguage) ?? "English";
        var codeMixStyles = new HashSet<string>
        {
            "Hinglish", "Tanglish", "Benglish", "Kanglish", "Tenglish",
            "Minglish", "Punglish", "Spanglish", "Franglais", "Portuñol",
            "Chinglish", "Japlish", "Konglish", "Arabizi", "Sheng", "Camfranglais",
        };
        _selectedTargetLanguage = codeMixStyles.Contains(storedTarget) ? "English" : storedTarget;

        _feedbackSoundName = Settings.GetString(Keys.FeedbackSoundName) ?? "Asterisk";
        _customSystemPrompt = Settings.GetString(Keys.CustomSystemPrompt) ?? "";
        _focusWords = Settings.GetString(Keys.FocusWords) ?? "";
        _favoriteFocusWords = new HashSet<string>(
            (Settings.GetString(Keys.FavoriteFocusWords) ?? "")
                .Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries));
        _selectedAudioDeviceUid = Settings.GetString(Keys.SelectedAudioDeviceUid) ?? "";

        // Auto-update defaults ON; only an explicit "false" disables it.
        _autoUpdateEnabled = Settings.GetString(Keys.AutoUpdateEnabled) != "false";

        // Everyone goes through setup once, existing users too (like the Mac app).
        _onboardingCompleted = Settings.GetBool(Keys.OnboardingCompleted, false);
        _syncNotesToAccount = Settings.GetBool(Keys.SyncNotesToAccount, true);
        _autoGenerateNotes = Settings.GetBool(Keys.AutoGenerateNotes, true);
        _captureSystemAudio = Settings.GetBool(Keys.CaptureSystemAudio, true);
        _profileName = Settings.GetString(Keys.ProfileName) ?? "";
        _profileJobTitle = Settings.GetString(Keys.ProfileJobTitle) ?? "";
        _profileCompany = Settings.GetString(Keys.ProfileCompany) ?? "";
        _profileCompanyAbout = Settings.GetString(Keys.ProfileCompanyAbout) ?? "";

        DeepgramService.OnPartialTranscript = text => OnUi(() => LiveTranscript = text);
        DeepgramService.OnConnectionError = message => ReportError(message, notify: true);

        TypeOverWatcher.OnCorrection = (corrected, original) => LearnWord(corrected, original);
    }

    // MARK: - Keyword learning (type-over)

    /// <summary>Start watching the focused field for a correction of the text just injected.</summary>
    public void NoteInjection(string text) => TypeOverWatcher.Watch(text);

    /// <summary>
    /// Auto-add a learned spelling to the focus-words dictionary (a spelling lock that biases Deepgram
    /// next time). <paramref name="original"/> is the word that was typed and corrected away from: any
    /// existing bare focus word that's <paramref name="original"/> or a close spelling-variant of it is
    /// removed first, so successive re-spellings of the same word collapse to just the latest rather
    /// than accumulating. Only single bare-word lines are ever removed — "trigger : replacement"
    /// entries and multi-word phrases are left untouched.
    /// </summary>
    public void LearnWord(string word, string original)
    {
        OnUi(() =>
        {
            var term = word.Trim();
            if (term.Length == 0) return;
            var originalLC = original.Trim().ToLowerInvariant();

            var lines = string.IsNullOrEmpty(_focusWords)
                ? new List<string>()
                : _focusWords.Split('\n').ToList();

            if (originalLC.Length > 0)
            {
                lines.RemoveAll(line =>
                {
                    var w = line.Trim();
                    if (w.Length == 0) return false;
                    if (w.Contains(':') || w.Contains(' ') || w.Contains('\t')) return false; // bare single word only
                    if (string.Equals(w, term, StringComparison.OrdinalIgnoreCase)) return false; // never the word we're adding
                    var wLC = w.ToLowerInvariant();
                    var dist = TypeOverDetector.Levenshtein(wLC, originalLC);
                    return dist <= Math.Max(2, Math.Max(wLC.Length, originalLC.Length) / 3);
                });
            }

            var exists = lines.Any(l => string.Equals(l.Trim(), term, StringComparison.OrdinalIgnoreCase));
            if (!exists) lines.Add(term);
            FocusWords = string.Join("\n", lines);
        });
    }

    // MARK: - Volatile UI state

    private RecordingState _recordingState = RecordingState.Idle;
    public RecordingState RecordingState { get => _recordingState; set => SetField(ref _recordingState, value); }

    public string LastTranscript { get; set; } = "";

    private string _liveTranscript = "";
    public string LiveTranscript { get => _liveTranscript; set => SetField(ref _liveTranscript, value); }

    private IReadOnlyList<DeepgramModel> _availableModels = Array.Empty<DeepgramModel>();
    public IReadOnlyList<DeepgramModel> AvailableModels { get => _availableModels; set => SetField(ref _availableModels, value); }

    private List<TranscriptEntry> _transcriptHistory = new();
    public IReadOnlyList<TranscriptEntry> TranscriptHistory => _transcriptHistory;

    public void RecordTranscript(string raw, string? processed)
    {
        OnUi(() =>
        {
            _transcriptHistory.Insert(0, new TranscriptEntry(DateTime.Now, raw, processed));
            if (_transcriptHistory.Count > TranscriptHistoryLimit)
                _transcriptHistory.RemoveRange(TranscriptHistoryLimit, _transcriptHistory.Count - TranscriptHistoryLimit);
            OnPropertyChanged(nameof(TranscriptHistory));
        });
    }

    public void ClearTranscriptHistory()
    {
        OnUi(() =>
        {
            _transcriptHistory.Clear();
            OnPropertyChanged(nameof(TranscriptHistory));
        });
    }

    private string? _transientError;
    public string? TransientError { get => _transientError; private set => SetField(ref _transientError, value); }

    /// <summary>
    /// Asks the tray to pop a notification, for errors the user must see even when the tray icon is
    /// hidden in the overflow area (the server can't be reached, sign-in needed). UI thread.
    /// </summary>
    public event Action<string>? NotificationRequested;

    /// <summary>Surface a non-fatal error to the user; auto-clears after 4 seconds.</summary>
    public void ReportError(string message, bool notify = false)
    {
        OnUi(() =>
        {
            if (notify) NotificationRequested?.Invoke(message);
            TransientError = message;
            int gen = ++_errorGeneration;
            _ = Task.Delay(4000).ContinueWith(_ => OnUi(() =>
            {
                if (_errorGeneration == gen) TransientError = null;
            }), TaskScheduler.Default);
        });
    }

    // MARK: - Persisted preferences

    private string _selectedModel;
    public string SelectedModel
    {
        get => _selectedModel;
        set { if (SetField(ref _selectedModel, value)) Settings.SetString(Keys.SelectedModel, value); }
    }

    private string _selectedLanguage;
    public string SelectedLanguage
    {
        get => _selectedLanguage;
        set { if (SetField(ref _selectedLanguage, value)) Settings.SetString(Keys.SelectedLanguage, value); }
    }

    private HotkeyOption _selectedHotkey;
    public HotkeyOption SelectedHotkey
    {
        get => _selectedHotkey;
        set { if (SetField(ref _selectedHotkey, value)) Settings.SetString(Keys.SelectedHotkey, value.ToRawValue()); }
    }

    private bool _correctionModeEnabled;
    public bool CorrectionModeEnabled
    {
        get => _correctionModeEnabled;
        set { if (SetField(ref _correctionModeEnabled, value)) Settings.SetBool(Keys.CorrectionModeEnabled, value); }
    }

    private bool _grammarCorrectionEnabled;
    public bool GrammarCorrectionEnabled
    {
        get => _grammarCorrectionEnabled;
        set { if (SetField(ref _grammarCorrectionEnabled, value)) Settings.SetBool(Keys.GrammarCorrectionEnabled, value); }
    }

    private bool _codeMixEnabled;
    public bool CodeMixEnabled
    {
        get => _codeMixEnabled;
        set { if (SetField(ref _codeMixEnabled, value)) Settings.SetBool(Keys.CodeMixEnabled, value); }
    }

    private string _selectedCodeMix;
    public string SelectedCodeMix
    {
        get => _selectedCodeMix;
        set { if (SetField(ref _selectedCodeMix, value)) Settings.SetString(Keys.SelectedCodeMix, value); }
    }

    private bool _targetLanguageEnabled;
    public bool TargetLanguageEnabled
    {
        get => _targetLanguageEnabled;
        set { if (SetField(ref _targetLanguageEnabled, value)) Settings.SetBool(Keys.TargetLanguageEnabled, value); }
    }

    private string _selectedTargetLanguage;
    public string SelectedTargetLanguage
    {
        get => _selectedTargetLanguage;
        set { if (SetField(ref _selectedTargetLanguage, value)) Settings.SetString(Keys.SelectedTargetLanguage, value); }
    }

    private string _feedbackSoundName;
    public string FeedbackSoundName
    {
        get => _feedbackSoundName;
        set { if (SetField(ref _feedbackSoundName, value)) Settings.SetString(Keys.FeedbackSoundName, value); }
    }

    private string _customSystemPrompt;
    public string CustomSystemPrompt
    {
        get => _customSystemPrompt;
        set { if (SetField(ref _customSystemPrompt, value)) Settings.SetString(Keys.CustomSystemPrompt, value); }
    }

    private string _focusWords;
    /// <summary>
    /// Focus-words dictionary — newline/comma-separated terms (names, emails, jargon) whose exact
    /// spelling matters. Fed to Deepgram as keyterms (Nova-3 only) and to the LLM as a glossary.
    /// Empty = disabled.
    /// </summary>
    public string FocusWords
    {
        get => _focusWords;
        set { if (SetField(ref _focusWords, value)) Settings.SetString(Keys.FocusWords, value); }
    }

    /// <summary>Parsed, de-duplicated focus-word trigger keys. Drives the Deepgram keyterm query.</summary>
    public IReadOnlyList<string> FocusWordTerms => FocusWordsDictionary.Keys(_focusWords);

    private HashSet<string> _favoriteFocusWords;
    /// <summary>
    /// Lowercased dictionary keys the user starred in the Dictionary tab. Purely a UI pin (favorites
    /// sort to the top of the entry list) — has no effect on recognition. Mirrors the macOS
    /// favorite_focus_words set.
    /// </summary>
    public IReadOnlySet<string> FavoriteFocusWords => _favoriteFocusWords;

    public bool IsFavoriteFocusWord(string key) => _favoriteFocusWords.Contains(key.ToLowerInvariant());

    public void SetFavoriteFocusWord(string key, bool favorite)
    {
        var k = key.ToLowerInvariant();
        bool changed = favorite ? _favoriteFocusWords.Add(k) : _favoriteFocusWords.Remove(k);
        if (!changed) return;
        Settings.SetString(Keys.FavoriteFocusWords, string.Join("\n", _favoriteFocusWords));
        OnPropertyChanged(nameof(FavoriteFocusWords));
    }

    private string _selectedAudioDeviceUid;
    public string SelectedAudioDeviceUid
    {
        get => _selectedAudioDeviceUid;
        set { if (SetField(ref _selectedAudioDeviceUid, value)) Settings.SetString(Keys.SelectedAudioDeviceUid, value); }
    }

    private bool _autoUpdateEnabled;
    public bool AutoUpdateEnabled
    {
        get => _autoUpdateEnabled;
        set { if (SetField(ref _autoUpdateEnabled, value)) Settings.SetBool(Keys.AutoUpdateEnabled, value); }
    }

    private IReadOnlyList<AudioInputDevice> _availableAudioDevices = Array.Empty<AudioInputDevice>();
    public IReadOnlyList<AudioInputDevice> AvailableAudioDevices { get => _availableAudioDevices; set => SetField(ref _availableAudioDevices, value); }

    public void RefreshAudioDevices()
    {
        var devices = AudioEngine.AvailableInputDevices();
        OnUi(() => AvailableAudioDevices = devices);
    }

    // MARK: - Setup, account and meeting notes

    private bool _onboardingCompleted;
    /// <summary>The first-run setup (sign in, microphone, practice) is done.</summary>
    public bool OnboardingCompleted
    {
        get => _onboardingCompleted;
        set { if (SetField(ref _onboardingCompleted, value)) Settings.SetBool(Keys.OnboardingCompleted, value); }
    }

    private bool _syncNotesToAccount;
    /// <summary>Send meetings' AI notes to the signed-in account (<c>karlo_panda_notes</c>, read by Oplo).</summary>
    public bool SyncNotesToAccount
    {
        get => _syncNotesToAccount;
        set { if (SetField(ref _syncNotesToAccount, value)) Settings.SetBool(Keys.SyncNotesToAccount, value); }
    }

    private bool _autoGenerateNotes;
    /// <summary>Write AI notes automatically when a meeting stops.</summary>
    public bool AutoGenerateNotes
    {
        get => _autoGenerateNotes;
        set { if (SetField(ref _autoGenerateNotes, value)) Settings.SetBool(Keys.AutoGenerateNotes, value); }
    }

    private bool _captureSystemAudio;
    /// <summary>Transcribe the other participants (system audio). Off = mic only.</summary>
    public bool CaptureSystemAudio
    {
        get => _captureSystemAudio;
        set { if (SetField(ref _captureSystemAudio, value)) Settings.SetBool(Keys.CaptureSystemAudio, value); }
    }

    private bool _isMeetingActive;
    /// <summary>A meeting is being recorded: dictation then doesn't mute system audio (the other people on the call).</summary>
    public bool IsMeetingActive { get => _isMeetingActive; set => SetField(ref _isMeetingActive, value); }

    /// <summary>AI runs on AgentPanda's server for any signed-in user (no keys or models to set up).</summary>
    public bool IsLlmConfigured => PandaBackend.Shared.IsSignedIn;

    private string _profileName;
    public string ProfileName
    {
        get => _profileName;
        set { if (SetField(ref _profileName, value)) Settings.SetString(Keys.ProfileName, value); }
    }

    private string _profileJobTitle;
    public string ProfileJobTitle
    {
        get => _profileJobTitle;
        set { if (SetField(ref _profileJobTitle, value)) Settings.SetString(Keys.ProfileJobTitle, value); }
    }

    private string _profileCompany;
    public string ProfileCompany
    {
        get => _profileCompany;
        set { if (SetField(ref _profileCompany, value)) Settings.SetString(Keys.ProfileCompany, value); }
    }

    private string _profileCompanyAbout;
    public string ProfileCompanyAbout
    {
        get => _profileCompanyAbout;
        set { if (SetField(ref _profileCompanyAbout, value)) Settings.SetString(Keys.ProfileCompanyAbout, value); }
    }

    /// <summary>Context for AI notes ("Me" is Asha, Product Manager at Acme).</summary>
    public UserProfile UserProfile => new(ProfileName, ProfileJobTitle, ProfileCompany, ProfileCompanyAbout);

    // MARK: - INotifyPropertyChanged

    public event PropertyChangedEventHandler? PropertyChanged;

    private void OnPropertyChanged([CallerMemberName] string? name = null)
        => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));

    private bool SetField<T>(ref T field, T value, [CallerMemberName] string? name = null)
    {
        if (EqualityComparer<T>.Default.Equals(field, value)) return false;
        field = value;
        OnPropertyChanged(name);
        return true;
    }

    /// <summary>Run on the WPF UI thread (or inline if already there / no app).</summary>
    internal static void OnUi(Action action)
    {
        var disp = Application.Current?.Dispatcher;
        if (disp == null || disp.CheckAccess()) action();
        else disp.BeginInvoke(action);
    }
}
