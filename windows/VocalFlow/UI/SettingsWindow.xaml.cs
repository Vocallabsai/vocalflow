using System.ComponentModel;
using System.Diagnostics;
using System.Reflection;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media.Animation;
using System.Windows.Navigation;
using VocalFlow.Core;
using VocalFlow.Services;
using Brush = System.Windows.Media.Brush;

namespace VocalFlow.UI;

/// <summary>
/// The settings window: a sidebar of section pills on the left, one page of cards on the right.
/// Port of the macOS SettingsView (SwiftUI sidebar + paged sections -> WPF). Simple toggles, the
/// profile and the custom-prompt field are data-bound to AppState; combos, the account, the model
/// list (from AgentPanda's server) and the Dictionary entry list are driven imperatively from here.
/// </summary>
public partial class SettingsWindow : Window
{
    private readonly AppState _appState;
    private readonly UpdaterManager _updater;
    private readonly AccountManager _account;
    private readonly Action _showSignIn;
    private readonly Action _openNotes;
    private bool _loading;

    // Sidebar navigation model: each section is one page. Mirrors the macOS SettingsSection.
    public enum Section { Account, Dictation, Transcription, AiPolish, Corrections, Dictionary, Meetings, Permissions, About }

    private sealed record SectionInfo(string Title, string Subtitle, string Glyph, string ChipBrushKey);

    private static readonly Dictionary<Section, SectionInfo> Sections = new()
    {
        [Section.Account] = new("Account", "Your AgentPanda account, and a little about you", "", "ChipVioletBrush"),
        [Section.Dictation] = new("Dictation", "Hotkey, feedback sound & microphone", "", "ChipHoneyBrush"),
        [Section.Transcription] = new("Transcription", "Speech to text on AgentPanda's servers", "", "ChipBlueBrush"),
        [Section.AiPolish] = new("AI Polish", "AI cleanup applied after transcription", "", "ChipMagentaBrush"),
        [Section.Corrections] = new("Corrections", "Spelling, grammar, code-mix & translation", "", "ChipEmeraldBrush"),
        [Section.Dictionary] = new("Dictionary", "Exact spellings & spoken text expansions", "", "ChipAmberBrush"),
        [Section.Meetings] = new("Meetings", "Meeting notes, system audio & sync", "", "ChipTealBrush"),
        [Section.Permissions] = new("Permissions", "System access AgentPanda needs to work", "", "ChipRedBrush"),
        [Section.About] = new("About", "Version & software updates", "", "ChipSlateBrush"),
    };

    private Section _section = Section.Dictation;

    private static readonly (string Name, string Description)[] CodeMixOptions =
    {
        ("Hinglish", "Hindi + English"), ("Tanglish", "Tamil + English"), ("Benglish", "Bengali + English"),
        ("Kanglish", "Kannada + English"), ("Tenglish", "Telugu + English"), ("Minglish", "Marathi + English"),
        ("Punglish", "Punjabi + English"), ("Spanglish", "Spanish + English"), ("Franglais", "French + English"),
        ("Portuñol", "Portuguese + Spanish"), ("Chinglish", "Chinese + English"), ("Japlish", "Japanese + English"),
        ("Konglish", "Korean + English"), ("Arabizi", "Arabic + English"), ("Sheng", "Swahili + English"),
        ("Camfranglais", "French + English + local languages"),
    };

    private static readonly string[] TargetLanguages =
    {
        "English", "Hindi", "Spanish", "French", "German", "Portuguese", "Japanese", "Korean", "Arabic", "Bengali",
        "Tamil", "Telugu", "Kannada", "Marathi", "Punjabi", "Russian", "Chinese (Simplified)", "Italian", "Dutch", "Swahili",
    };

    public SettingsWindow(AppState appState, UpdaterManager updater, AccountManager account,
                          Action showSignIn, Action openNotes)
    {
        InitializeComponent();
        Icon = IconFactory.AppImage();
        _appState = appState;
        _updater = updater;
        _account = account;
        _showSignIn = showSignIn;
        _openNotes = openNotes;
        DataContext = appState;
        _appState.PropertyChanged += OnAppStateChanged;
        _account.SessionChanged += OnSessionChanged;
        _updater.StatusChanged += OnUpdaterStatus;
        _updater.BusyChanged += OnUpdaterBusy;
        Loaded += OnLoaded;
        Closed += OnSettingsClosed;
    }

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        ThemeHelper.UseDarkTitleBar(this);
    }

    private void OnLoaded(object sender, RoutedEventArgs e)
    {
        _loading = true;

        // Static combos
        HotkeyCombo.ItemsSource = HotkeyOptionExtensions.All.Select(h => h.DisplayName()).ToList();
        HotkeyCombo.SelectedIndex = HotkeyOptionExtensions.All.ToList().IndexOf(_appState.SelectedHotkey);

        var feedback = new List<string> { "None (muted)" };
        feedback.AddRange(FeedbackSound.Options);
        FeedbackCombo.ItemsSource = feedback;
        FeedbackCombo.SelectedItem = string.IsNullOrEmpty(_appState.FeedbackSoundName) ? "None (muted)" : _appState.FeedbackSoundName;

        var codeMix = new List<string> { "Select…" };
        codeMix.AddRange(CodeMixOptions.Select(o => $"{o.Name} ({o.Description})"));
        CodeMixStyleCombo.ItemsSource = codeMix;
        SelectCodeMixStyle(_appState.SelectedCodeMix);

        TargetCombo.ItemsSource = TargetLanguages;
        TargetCombo.SelectedItem = TargetLanguages.Contains(_appState.SelectedTargetLanguage)
            ? _appState.SelectedTargetLanguage : "English";

        // Models
        RebuildModelCombo();

        var version = Assembly.GetExecutingAssembly().GetName().Version?.ToString(3) ?? "?";
        VersionText.Text = version;
        SidebarVersion.Text = $"Version {version}";

        RebuildDictList();

        _loading = false;

        ApplySection(animated: false);
        RebuildMicCombo();
        _appState.RefreshAudioDevices();
        RenderAccount();

        // The model list comes from AgentPanda's server once signed in.
        if (_appState.AvailableModels.Count == 0 && _account.IsSignedIn)
            _ = FetchModelsAsync();
        // Shows the truth when the window opens: a session that ended elsewhere signs out here.
        _ = _account.EnsureFreshTokenAsync();
    }

    /// <summary>Open on a given page (e.g. Account from the tray).</summary>
    public void ShowSection(Section section)
    {
        _section = section;
        NavFor(section).IsChecked = true;
        if (IsLoaded) ApplySection(animated: false);
    }

    private void OnAppStateChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(AppState.AvailableAudioDevices))
            RebuildMicCombo();
        else if (e.PropertyName == nameof(AppState.FocusWords))
            RebuildDictList(); // e.g. type-over auto-learn appended a word while the window is open
    }

    // MARK: - Sidebar navigation / paging

    private void OnNavChecked(object sender, RoutedEventArgs e)
    {
        if (!IsInitialized || _loading) return;
        var section = sender switch
        {
            _ when ReferenceEquals(sender, NavAccount) => Section.Account,
            _ when ReferenceEquals(sender, NavDictation) => Section.Dictation,
            _ when ReferenceEquals(sender, NavTranscription) => Section.Transcription,
            _ when ReferenceEquals(sender, NavAiPolish) => Section.AiPolish,
            _ when ReferenceEquals(sender, NavCorrections) => Section.Corrections,
            _ when ReferenceEquals(sender, NavDictionary) => Section.Dictionary,
            _ when ReferenceEquals(sender, NavMeetings) => Section.Meetings,
            _ when ReferenceEquals(sender, NavPermissions) => Section.Permissions,
            _ => Section.About,
        };
        if (section == _section) return;
        _section = section;
        ApplySection(animated: true);
    }

    private RadioButton NavFor(Section s) => s switch
    {
        Section.Account => NavAccount,
        Section.Dictation => NavDictation,
        Section.Transcription => NavTranscription,
        Section.AiPolish => NavAiPolish,
        Section.Corrections => NavCorrections,
        Section.Dictionary => NavDictionary,
        Section.Meetings => NavMeetings,
        Section.Permissions => NavPermissions,
        _ => NavAbout,
    };

    private FrameworkElement PageFor(Section s) => s switch
    {
        Section.Account => PageAccount,
        Section.Dictation => PageDictation,
        Section.Transcription => PageTranscription,
        Section.AiPolish => PageAiPolish,
        Section.Corrections => PageCorrections,
        Section.Dictionary => PageDictionary,
        Section.Meetings => PageMeetings,
        Section.Permissions => PagePermissions,
        _ => PageAbout,
    };

    /// <summary>Retarget the page header, show only the active page, and crossfade it in.</summary>
    private void ApplySection(bool animated)
    {
        var info = Sections[_section];
        HeaderTitle.Text = info.Title;
        HeaderSubtitle.Text = info.Subtitle;
        HeaderGlyph.Text = info.Glyph;
        var chip = (Brush)FindResource(info.ChipBrushKey);
        HeaderChip.Background = chip;
        // Text on honey chips is the dark on-accent colour, never white.
        HeaderGlyph.Foreground = info.ChipBrushKey is "ChipHoneyBrush" or "ChipAmberBrush"
            ? (Brush)FindResource("OnAccentBrush") : System.Windows.Media.Brushes.White;
        if (chip is System.Windows.Media.SolidColorBrush solid)
            HeaderChipGlow.Color = solid.Color;

        foreach (Section s in Enum.GetValues<Section>())
            PageFor(s).Visibility = s == _section ? Visibility.Visible : Visibility.Collapsed;

        PageScroll.ScrollToTop();
        if (animated)
            PageHost.BeginAnimation(OpacityProperty,
                new DoubleAnimation(0, 1, TimeSpan.FromMilliseconds(150)));
    }

    // MARK: - Account

    private void OnSessionChanged(AuthSession? session) => Dispatcher.BeginInvoke(() =>
    {
        RenderAccount();
        if (session != null && _appState.AvailableModels.Count == 0) _ = FetchModelsAsync();
    });

    private void RenderAccount()
    {
        var session = _account.Session;
        AccountSignedIn.Visibility = session != null ? Visibility.Visible : Visibility.Collapsed;
        AccountSignedOut.Visibility = session == null ? Visibility.Visible : Visibility.Collapsed;
        if (session != null)
        {
            AccountName.Text = string.IsNullOrWhiteSpace(session.Name) ? "Your account" : session.Name;
            AccountPhone.Text = PhoneCountries.MaskedE164(session.Phone);
        }
        UpdateLlmDependentState();
    }

    private void OnSignOut(object sender, RoutedEventArgs e)
    {
        var choice = MessageBox.Show(this,
            "You'll need your phone number and a code to sign in again. Your notes stay on this PC.",
            "Sign out of AgentPanda?", MessageBoxButton.OKCancel, MessageBoxImage.Question, MessageBoxResult.Cancel);
        if (choice != MessageBoxResult.OK) return;
        _account.SignOut();
        Close();
    }

    private void OnSignIn(object sender, RoutedEventArgs e) => _showSignIn();

    private void OnOpenNotes(object sender, RoutedEventArgs e) => _openNotes();

    // MARK: - Speech-to-text models (from AgentPanda's server)

    private async void OnRefreshModels(object sender, RoutedEventArgs e) => await FetchModelsAsync();

    private async Task<bool> FetchModelsAsync()
    {
        ModelsRefreshBtn.IsEnabled = false;
        ModelsError.Visibility = Visibility.Collapsed;
        try
        {
            var models = await _appState.DeepgramService.FetchModelsAsync();
            if (models.Count == 0)
            {
                ShowError(ModelsError, "AgentPanda's server returned no streaming models.");
                return false;
            }
            _appState.AvailableModels = models;
            if (!models.Any(m => m.CanonicalName == _appState.SelectedModel))
                _appState.SelectedModel = models[0].CanonicalName;
            RebuildModelCombo();
            ResetLanguageForCurrentModel();
            return true;
        }
        catch (ApiException ex)
        {
            ShowError(ModelsError, ex.UserMessage);
            return false;
        }
        catch (Exception ex)
        {
            ShowError(ModelsError, ex.Message);
            return false;
        }
        finally { ModelsRefreshBtn.IsEnabled = true; }
    }

    private void RebuildModelCombo()
    {
        _loading = true;
        if (_appState.AvailableModels.Count > 0)
            ModelCombo.ItemsSource = _appState.AvailableModels.Select(m => m.CanonicalName).ToList();
        ModelCombo.Text = _appState.SelectedModel;

        RebuildLanguageCombo();
        _loading = false;
    }

    private void RebuildLanguageCombo()
    {
        var langs = _appState.AvailableModels.FirstOrDefault(m => m.CanonicalName == _appState.SelectedModel)?.Languages
                    ?? Array.Empty<string>();
        if (langs.Count > 0 && ModelPanel.Visibility == Visibility.Visible)
        {
            LanguagePanel.Visibility = Visibility.Visible;
            LanguageCombo.ItemsSource = langs.Select(l => l == "multi" ? "multi (Code-switching)" : l).ToList();
            var idx = langs.ToList().IndexOf(_appState.SelectedLanguage);
            LanguageCombo.SelectedIndex = idx >= 0 ? idx : 0;
        }
        else
        {
            LanguagePanel.Visibility = Visibility.Collapsed;
        }
    }

    private void OnModelChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_loading || ModelCombo.SelectedItem is not string model) return;
        _appState.SelectedModel = model;
        ResetLanguageForCurrentModel();
        RebuildLanguageCombo();
    }

    private void OnModelTextCommitted(object sender, RoutedEventArgs e)
    {
        if (_loading) return;
        var text = ModelCombo.Text?.Trim() ?? "";
        if (!string.IsNullOrEmpty(text) && text != _appState.SelectedModel)
        {
            _appState.SelectedModel = text;
            RebuildLanguageCombo();
        }
    }

    private void OnLanguageChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_loading) return;
        var langs = _appState.AvailableModels.FirstOrDefault(m => m.CanonicalName == _appState.SelectedModel)?.Languages
                    ?? Array.Empty<string>();
        int idx = LanguageCombo.SelectedIndex;
        if (idx >= 0 && idx < langs.Count) _appState.SelectedLanguage = langs[idx];
    }

    private void ResetLanguageForCurrentModel()
    {
        var langs = _appState.AvailableModels.FirstOrDefault(m => m.CanonicalName == _appState.SelectedModel)?.Languages
                    ?? Array.Empty<string>();
        if (langs.Count > 0 && !langs.Contains(_appState.SelectedLanguage))
            _appState.SelectedLanguage = langs[0];
    }

    // MARK: - Corrections / custom prompt gating

    private void UpdateLlmDependentState()
    {
        // AI runs on AgentPanda's server for any signed-in user.
        bool configured = _account.IsSignedIn;
        AiPolishSignedOut.Visibility = configured ? Visibility.Collapsed : Visibility.Visible;
        SpellingToggle.IsEnabled = configured;
        GrammarToggle.IsEnabled = configured;
        CodeMixToggle.IsEnabled = configured;
        TargetToggle.IsEnabled = configured;
        CodeMixStyleCombo.IsEnabled = configured;
        TargetCombo.IsEnabled = configured;
        CustomPromptBox.IsEnabled = configured;
        CorrectionsHint.Visibility = configured ? Visibility.Collapsed : Visibility.Visible;
    }

    private void SelectCodeMixStyle(string name)
    {
        var idx = Array.FindIndex(CodeMixOptions, o => o.Name == name);
        CodeMixStyleCombo.SelectedIndex = idx >= 0 ? idx + 1 : 0; // +1 for the "Select…" entry
    }

    private void OnCodeMixStyleChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_loading) return;
        int idx = CodeMixStyleCombo.SelectedIndex;
        _appState.SelectedCodeMix = idx <= 0 ? "" : CodeMixOptions[idx - 1].Name;
    }

    private void OnTargetChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_loading || TargetCombo.SelectedItem is not string lang) return;
        _appState.SelectedTargetLanguage = lang;
    }

    // MARK: - Dictionary (a managed view over the focus-words string)

    /// <summary>One row of the Dictionary entry list. Rebuilt wholesale on every change.</summary>
    public sealed class DictRow
    {
        public required DictionaryEntry Entry { get; init; }
        public required bool IsFavorite { get; init; }
        public required bool IsEditing { get; init; }
        public required bool ShowDivider { get; init; }
        public string Key => Entry.Key;
        /// <summary>Second line for expansions; empty (hidden) for plain spelling entries.</summary>
        public string Expansion => Entry.Value == Entry.Key ? "" : $"→ {Entry.Value}";
    }

    /// <summary>Original key of the entry being edited; null = the form adds a new entry.</summary>
    private string? _editingKey;

    private IReadOnlyList<DictionaryEntry> DictionaryEntries => FocusWordsDictionary.ParseEntries(_appState.FocusWords);

    /// <summary>
    /// Serialize back to the newline "key : value" format FocusWordsDictionary parses (and the
    /// type-over auto-learn appends to). Plain entries (value == key) serialize as just the key.
    /// </summary>
    private void SaveDictEntries(IEnumerable<DictionaryEntry> entries)
    {
        _appState.FocusWords = string.Join("\n",
            entries.Select(en => en.Key == en.Value ? en.Key : $"{en.Key} : {en.Value}"));
    }

    private void RebuildDictList()
    {
        var all = DictionaryEntries;
        // Favorites pinned first; original order preserved within each group.
        var displayed = all.Where(en => _appState.IsFavoriteFocusWord(en.Key))
            .Concat(all.Where(en => !_appState.IsFavoriteFocusWord(en.Key)))
            .ToList();

        DictListTitle.Text = $"Entries ({all.Count})";
        DictEmptyText.Visibility = all.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        DictList.ItemsSource = displayed.Select((en, i) => new DictRow
        {
            Entry = en,
            IsFavorite = _appState.IsFavoriteFocusWord(en.Key),
            IsEditing = _editingKey == en.Key,
            ShowDivider = i > 0,
        }).ToList();
    }

    private void OnDictFormChanged(object sender, TextChangedEventArgs e)
        => DictCommitBtn.IsEnabled = DictWordBox.Text.Trim().Length > 0;

    private void OnDictFormKeyDown(object sender, System.Windows.Input.KeyEventArgs e)
    {
        if (e.Key != Key.Enter) return;
        CommitDictEntry();
        e.Handled = true;
    }

    private void OnDictCommit(object sender, RoutedEventArgs e) => CommitDictEntry();

    private void CommitDictEntry()
    {
        var trigger = DictWordBox.Text.Trim();
        var repl = DictReplacementBox.Text.Trim();
        if (trigger.Length == 0) return;
        var entry = new DictionaryEntry(trigger, repl.Length == 0 ? trigger : repl);

        var entries = DictionaryEntries.ToList();
        int editIdx = _editingKey == null ? -1 : entries.FindIndex(en => en.Key == _editingKey);
        if (editIdx >= 0)
        {
            // Carry a favorite across a rename.
            if (_editingKey != null && _appState.IsFavoriteFocusWord(_editingKey) &&
                !string.Equals(_editingKey, trigger, StringComparison.OrdinalIgnoreCase))
            {
                _appState.SetFavoriteFocusWord(_editingKey, false);
                _appState.SetFavoriteFocusWord(trigger, true);
            }
            entries[editIdx] = entry;
        }
        else
        {
            int existing = entries.FindIndex(en => string.Equals(en.Key, trigger, StringComparison.OrdinalIgnoreCase));
            if (existing >= 0) entries[existing] = entry; // re-adding an existing trigger updates it
            else entries.Add(entry);
        }
        ResetDictForm();
        SaveDictEntries(entries); // triggers RebuildDictList via the FocusWords property change
        DictWordBox.Focus();
    }

    private void OnDictCancelEdit(object sender, RoutedEventArgs e)
    {
        ResetDictForm();
        RebuildDictList(); // drop the row's editing highlight
    }

    private void ResetDictForm()
    {
        _editingKey = null;
        DictWordBox.Text = "";
        DictReplacementBox.Text = "";
        DictFormTitle.Text = "Add Entry";
        DictCommitBtn.Content = "Add to Dictionary";
        DictCancelBtn.Visibility = Visibility.Collapsed;
    }

    private static DictRow? RowOf(object sender) => (sender as FrameworkElement)?.DataContext as DictRow;

    private void OnDictFavorite(object sender, RoutedEventArgs e)
    {
        if (RowOf(sender) is not { } row) return;
        _appState.SetFavoriteFocusWord(row.Key, !row.IsFavorite);
        RebuildDictList();
    }

    private void OnDictEdit(object sender, RoutedEventArgs e)
    {
        if (RowOf(sender) is not { } row) return;
        _editingKey = row.Key;
        DictWordBox.Text = row.Entry.Key;
        DictReplacementBox.Text = row.Entry.Value == row.Entry.Key ? "" : row.Entry.Value;
        DictFormTitle.Text = $"Edit “{row.Key}”";
        DictCommitBtn.Content = "Save Changes";
        DictCancelBtn.Visibility = Visibility.Visible;
        RebuildDictList(); // highlight the row being edited
        DictWordBox.Focus();
    }

    private void OnDictDelete(object sender, RoutedEventArgs e)
    {
        if (RowOf(sender) is not { } row) return;
        if (_editingKey == row.Key) ResetDictForm();
        _appState.SetFavoriteFocusWord(row.Key, false);
        SaveDictEntries(DictionaryEntries.Where(en => en.Key != row.Key));
    }

    // MARK: - Microphone

    private void RebuildMicCombo()
    {
        _loading = true;
        var items = new List<string> { "System default" };
        items.AddRange(_appState.AvailableAudioDevices.Select(d => d.Name));

        bool stale = !string.IsNullOrEmpty(_appState.SelectedAudioDeviceUid) &&
                     !_appState.AvailableAudioDevices.Any(d => d.Id == _appState.SelectedAudioDeviceUid);
        if (stale) items.Add($"Unavailable ({_appState.SelectedAudioDeviceUid})");

        MicCombo.ItemsSource = items;

        if (string.IsNullOrEmpty(_appState.SelectedAudioDeviceUid))
            MicCombo.SelectedIndex = 0;
        else
        {
            var devIdx = _appState.AvailableAudioDevices.ToList().FindIndex(d => d.Id == _appState.SelectedAudioDeviceUid);
            MicCombo.SelectedIndex = devIdx >= 0 ? devIdx + 1 : items.Count - 1;
        }
        _loading = false;
    }

    private void OnMicChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_loading) return;
        int idx = MicCombo.SelectedIndex;
        if (idx <= 0) { _appState.SelectedAudioDeviceUid = ""; return; }
        var devices = _appState.AvailableAudioDevices;
        if (idx - 1 < devices.Count) _appState.SelectedAudioDeviceUid = devices[idx - 1].Id;
        // else: the stale "Unavailable" entry — leave the persisted uid untouched.
    }

    private void OnRefreshMics(object sender, RoutedEventArgs e) => _appState.RefreshAudioDevices();

    // MARK: - Hotkey / feedback

    private void OnHotkeyChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_loading) return;
        int idx = HotkeyCombo.SelectedIndex;
        if (idx >= 0) _appState.SelectedHotkey = HotkeyOptionExtensions.All[idx];
    }

    private void OnFeedbackChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_loading) return;
        if (FeedbackCombo.SelectedItem is not string name) return;
        var value = name == "None (muted)" ? "" : name;
        _appState.FeedbackSoundName = value;
        if (!string.IsNullOrEmpty(value)) FeedbackSound.Play(value);
    }

    // MARK: - Permissions

    private void OnOpenMicPrivacy(object sender, RoutedEventArgs e)
    {
        try { Process.Start(new ProcessStartInfo("ms-settings:privacy-microphone") { UseShellExecute = true }); }
        catch { }
    }

    // MARK: - Updates

    private async void OnCheckForUpdates(object sender, RoutedEventArgs e)
        => await _updater.CheckForUpdatesAsync(userInitiated: true);

    private void OnUpdaterStatus(string status) => UpdateStatus.Text = status;

    private void OnUpdaterBusy(bool busy) => CheckUpdateBtn.IsEnabled = !busy;

    private void OnSettingsClosed(object? sender, EventArgs e)
    {
        _updater.StatusChanged -= OnUpdaterStatus;
        _updater.BusyChanged -= OnUpdaterBusy;
        _appState.PropertyChanged -= OnAppStateChanged;
        _account.SessionChanged -= OnSessionChanged;
    }

    // MARK: - Misc

    private static void ShowError(System.Windows.Controls.TextBlock target, string message)
    {
        target.Text = message;
        target.Visibility = Visibility.Visible;
    }

    private void OnNavigate(object sender, RequestNavigateEventArgs e)
    {
        try { Process.Start(new ProcessStartInfo(e.Uri.AbsoluteUri) { UseShellExecute = true }); } catch { }
        e.Handled = true;
    }
}
