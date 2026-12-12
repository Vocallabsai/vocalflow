using System.ComponentModel;
using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using VocalFlow.Core;
using VocalFlow.Services;

namespace VocalFlow.UI;

/// <summary>
/// Meeting notes (port of the macOS notes window, timeline + NoteDetailView): the list of meetings on
/// the left; the selected note on the right with its title, time, AI notes (rendered Markdown), the
/// user's own notes and the transcript with speaker labels. Start/stop recording, (re)generate the AI
/// notes, copy, delete.
/// </summary>
public partial class NotesWindow : Window
{
    /// <summary>One row of the meetings list.</summary>
    public sealed record NoteRow(Guid Id, string Title, string Subtitle, Visibility RecordingVisibility);

    private readonly AppState _appState;
    private readonly NotesStore _store;
    private readonly MeetingRecorder _recorder;
    private readonly Func<bool> _requireSignIn;
    private readonly Action _openSettings;

    private Guid? _selectedId;
    private List<TranscriptSegment> _segments = new();
    private bool _rebuildingList;
    private bool _loadingDetail;
    private readonly DispatcherTimer _saveMyNotes = new() { Interval = TimeSpan.FromMilliseconds(800) };
    private readonly DispatcherTimer _clock = new() { Interval = TimeSpan.FromSeconds(1) };
    private string? _dismissedError;

    public NotesWindow(AppState appState, NotesStore store, MeetingRecorder recorder,
                       Func<bool> requireSignIn, Action openSettings)
    {
        InitializeComponent();
        Icon = IconFactory.AppImage();
        _appState = appState;
        _store = store;
        _recorder = recorder;
        _requireSignIn = requireSignIn;
        _openSettings = openSettings;

        _store.NotesChanged += OnNotesChanged;
        _recorder.PropertyChanged += OnRecorderChanged;
        _saveMyNotes.Tick += (_, _) => SaveMyNotes();
        _clock.Tick += (_, _) => RenderLive();
        _clock.Start();
        Closed += (_, _) =>
        {
            SaveTitle();
            SaveMyNotes();
            _clock.Stop();
            _store.NotesChanged -= OnNotesChanged;
            _recorder.PropertyChanged -= OnRecorderChanged;
        };

        RebuildList();
        Select(_recorder.ActiveNoteId ?? _store.Notes.FirstOrDefault()?.Id);
    }

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        ThemeHelper.UseDarkTitleBar(this);
    }

    /// <summary>Show a note (e.g. the meeting that just started from the tray).</summary>
    public void Select(Guid? noteId)
    {
        if (noteId == _selectedId && noteId != null) return;
        SaveTitle();
        SaveMyNotes();
        _selectedId = noteId;
        _rebuildingList = true;
        NotesList.SelectedItem = NotesList.Items.Cast<NoteRow>().FirstOrDefault(r => r.Id == noteId);
        _rebuildingList = false;
        if (NotesList.SelectedItem != null) NotesList.ScrollIntoView(NotesList.SelectedItem);
        LoadDetail(chooseTab: true);
    }

    // MARK: - List

    private void OnNotesChanged() => Dispatcher.BeginInvoke(() =>
    {
        RebuildList();
        if (_selectedId is { } id && _store.Note(id) == null) Select(_store.Notes.FirstOrDefault()?.Id);
        else LoadDetail(chooseTab: false);
    });

    private void RebuildList()
    {
        _rebuildingList = true;
        var rows = _store.Notes
            .OrderByDescending(n => n.ListDate)
            .Select(n => new NoteRow(n.Id, n.DisplayTitle, Subtitle(n),
                _recorder.ActiveNoteId == n.Id ? Visibility.Visible : Visibility.Collapsed))
            .ToList();
        NotesList.ItemsSource = rows;
        NotesList.SelectedItem = rows.FirstOrDefault(r => r.Id == _selectedId);
        EmptyListText.Visibility = rows.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        _rebuildingList = false;
    }

    private static string Subtitle(Note note)
    {
        var local = note.ListDate.ToLocalTime();
        var day = local.Date == DateTime.Today ? "Today"
            : local.Date == DateTime.Today.AddDays(-1) ? "Yesterday"
            : local.ToString("ddd d MMM", CultureInfo.CurrentCulture);
        var ai = note.HasEnhancedNotes ? "  ·  AI notes" : "";
        return $"{day}, {local.ToString("t", CultureInfo.CurrentCulture)}{ai}";
    }

    private void OnNoteSelected(object sender, SelectionChangedEventArgs e)
    {
        if (_rebuildingList || NotesList.SelectedItem is not NoteRow row) return;
        Select(row.Id);
    }

    // MARK: - Detail

    private Note? Selected => _selectedId is { } id ? _store.Note(id) : null;

    private bool IsRecordingSelected => _recorder.IsRecording && _recorder.ActiveNoteId == _selectedId;

    private void LoadDetail(bool chooseTab)
    {
        var note = Selected;
        EmptyState.Visibility = note == null ? Visibility.Visible : Visibility.Collapsed;
        DetailPanel.Visibility = note == null ? Visibility.Collapsed : Visibility.Visible;
        if (note == null) return;

        _loadingDetail = true;
        if (!TitleBox.IsKeyboardFocused) TitleBox.Text = note.DisplayTitle;
        if (!MyNotesBox.IsKeyboardFocused && !_saveMyNotes.IsEnabled) MyNotesBox.Text = note.UserNotes;
        _loadingDetail = false;
        MetaText.Text = Meta(note);

        _segments = _recorder.ActiveNoteId == note.Id ? _recorder.Segments.ToList() : _store.Segments(note.Id);
        RenderAiNotes(note);
        RenderTranscript();
        RenderMyNotesPlaceholder();

        if (chooseTab)
        {
            var tab = note.HasEnhancedNotes ? TabAi : IsRecordingSelected || _segments.Count > 0 ? TabTranscript : TabMine;
            tab.IsChecked = true;
            ShowTab();
        }
        RenderButtons();
        RenderLive();
        RenderError();
    }

    private static string Meta(Note note)
    {
        var start = note.ListDate.ToLocalTime();
        var text = start.ToString("dddd, d MMMM yyyy, h:mm tt", CultureInfo.CurrentCulture);
        if (note.StartedAt is { } s && note.EndedAt is { } e && e > s)
        {
            var minutes = (int)Math.Round((e - s).TotalMinutes);
            text += minutes < 1 ? "  ·  under a minute" : $"  ·  {minutes} min";
        }
        return text;
    }

    private void RenderAiNotes(Note note)
    {
        if (_recorder.IsEnhancing(note.Id))
        {
            AiNotesView.Visibility = Visibility.Collapsed;
            AiEmpty.Text = "Writing your notes…";
            AiEmpty.Visibility = Visibility.Visible;
            return;
        }
        if (note.HasEnhancedNotes)
        {
            AiNotesView.Document = MarkdownRenderer.Notes(note.EnhancedNotes!);
            AiNotesView.Visibility = Visibility.Visible;
            AiEmpty.Visibility = Visibility.Collapsed;
            return;
        }
        AiNotesView.Visibility = Visibility.Collapsed;
        AiEmpty.Text = IsRecordingSelected
            ? "AI notes are written when the meeting stops."
            : "No AI notes yet. Click Generate notes to write them from the transcript and your notes.";
        AiEmpty.Visibility = Visibility.Visible;
    }

    private void RenderTranscript()
    {
        var turns = NoteEnhancer.Turns(_segments);
        var atBottom = TranscriptView.VerticalOffset + TranscriptView.ViewportHeight >= TranscriptView.ExtentHeight - 24;
        TranscriptView.Document = MarkdownRenderer.Transcript(turns);
        TranscriptView.Visibility = turns.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        TranscriptEmpty.Visibility = turns.Count > 0 ? Visibility.Collapsed : Visibility.Visible;
        // Follow a live transcript unless the user scrolled up.
        if (IsRecordingSelected && atBottom) TranscriptView.ScrollToEnd();
    }

    private void RenderButtons()
    {
        var note = Selected;
        if (note == null) return;
        var otherRecording = _recorder.State != MeetingRecorder.RecorderState.Idle && _recorder.ActiveNoteId != note.Id;
        if (IsRecordingSelected)
        {
            RecordButton.Content = "■  Stop recording";
            RecordButton.Style = (Style)FindResource("DangerButton");
            RecordButton.IsEnabled = true;
        }
        else
        {
            RecordButton.Content = _recorder.State == MeetingRecorder.RecorderState.Stopping && _recorder.ActiveNoteId == note.Id
                ? "Finishing transcript…"
                : otherRecording ? "Another note is recording" : _segments.Count > 0 ? "●  Resume recording" : "●  Start recording";
            RecordButton.Style = (Style)FindResource("AccentButton");
            RecordButton.IsEnabled = _recorder.State == MeetingRecorder.RecorderState.Idle;
        }

        EnhanceButton.Content = _recorder.IsEnhancing(note.Id) ? "Writing notes…"
            : note.HasEnhancedNotes ? "↻  Regenerate notes" : "✦  Generate notes";
        EnhanceButton.IsEnabled = _recorder.CanEnhance(note.Id);
        CopyNotesButton.IsEnabled = note.HasEnhancedNotes || !string.IsNullOrWhiteSpace(note.UserNotes);
        CopyTranscriptButton.IsEnabled = _segments.Count > 0;
        DeleteButton.IsEnabled = _recorder.ActiveNoteId != note.Id;
    }

    private void RenderLive()
    {
        var live = IsRecordingSelected;
        LiveBar.Visibility = live ? Visibility.Visible : Visibility.Collapsed;
        NewMeetingText.Text = _recorder.IsRecording ? "■  Stop meeting notes" : "●  Start meeting notes";
        if (!live) return;
        var elapsed = _recorder.RecordingStartedAt is { } started ? DateTimeOffset.UtcNow - started : TimeSpan.Zero;
        LiveStatus.Text = $"Recording  {(int)elapsed.TotalMinutes:00}:{elapsed.Seconds:00}";
        LiveMe.Text = string.IsNullOrEmpty(_recorder.InterimMe) ? "" : $"Me: {_recorder.InterimMe}";
        LiveThem.Text = string.IsNullOrEmpty(_recorder.InterimThem) ? "" : $"Them: {_recorder.InterimThem}";
        LiveMe.Visibility = LiveMe.Text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        LiveThem.Visibility = LiveThem.Text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    private void RenderError()
    {
        var error = _recorder.LastError ?? _store.LastError;
        var show = !string.IsNullOrEmpty(error) && error != _dismissedError;
        ErrorText.Text = error ?? "";
        ErrorBanner.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
    }

    private void OnDismissError(object sender, RoutedEventArgs e)
    {
        _dismissedError = ErrorText.Text;
        _recorder.LastError = null;
        RenderError();
    }

    private void OnRecorderChanged(object? sender, PropertyChangedEventArgs e) => Dispatcher.BeginInvoke(() =>
    {
        switch (e.PropertyName)
        {
            case nameof(MeetingRecorder.Segments):
                if (_recorder.ActiveNoteId == _selectedId && _selectedId != null)
                {
                    _segments = _recorder.Segments.ToList();
                    RenderTranscript();
                    RenderButtons();
                }
                break;
            case nameof(MeetingRecorder.InterimMe):
            case nameof(MeetingRecorder.InterimThem):
                RenderLive();
                break;
            case nameof(MeetingRecorder.LastError):
                _dismissedError = null;
                RenderError();
                break;
            default:
                // State, active note, AI notes being written.
                RebuildList();
                LoadDetail(chooseTab: false);
                break;
        }
    });

    // MARK: - Tabs

    private void OnTabChecked(object sender, RoutedEventArgs e) => ShowTab();

    private void ShowTab()
    {
        AiPane.Visibility = TabAi.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;
        MinePane.Visibility = TabMine.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;
        TranscriptPane.Visibility = TabTranscript.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;
    }

    // MARK: - Editing

    private void OnTitleKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Enter) return;
        e.Handled = true;
        SaveTitle();
        Keyboard.ClearFocus();
    }

    private void OnTitleCommitted(object sender, KeyboardFocusChangedEventArgs e) => SaveTitle();

    private void SaveTitle()
    {
        if (Selected is not { } note) return;
        var title = TitleBox.Text.Trim();
        if (title.Length == 0 || title == note.DisplayTitle) return;
        _store.Save(note with { Title = title });
    }

    private void OnMyNotesChanged(object sender, TextChangedEventArgs e)
    {
        RenderMyNotesPlaceholder();
        if (_loadingDetail) return;
        _saveMyNotes.Stop();
        _saveMyNotes.Start();
    }

    private void SaveMyNotes()
    {
        if (!_saveMyNotes.IsEnabled) return;
        _saveMyNotes.Stop();
        if (Selected is not { } note || note.UserNotes == MyNotesBox.Text) return;
        _store.Save(note with { UserNotes = MyNotesBox.Text });
    }

    private void RenderMyNotesPlaceholder()
        => MyNotesPlaceholder.Visibility = MyNotesBox.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;

    // MARK: - Actions

    private async void OnNewMeeting(object sender, RoutedEventArgs e)
    {
        if (_recorder.IsRecording)
        {
            await _recorder.StopAsync();
            return;
        }
        if (_recorder.State != MeetingRecorder.RecorderState.Idle || !_requireSignIn()) return;
        var note = _store.CreateNote();
        Select(note.Id);
        _recorder.Start(note.Id);
    }

    private async void OnRecord(object sender, RoutedEventArgs e)
    {
        if (Selected is not { } note) return;
        if (IsRecordingSelected)
        {
            await _recorder.StopAsync();
            return;
        }
        if (_recorder.State != MeetingRecorder.RecorderState.Idle || !_requireSignIn()) return;
        SaveMyNotes();
        _recorder.Start(note.Id);
        TabTranscript.IsChecked = true;
    }

    private async void OnEnhance(object sender, RoutedEventArgs e)
    {
        if (Selected is not { } note) return;
        SaveTitle();
        SaveMyNotes();
        TabAi.IsChecked = true;
        await _recorder.EnhanceAsync(note.Id);
    }

    private void OnCopyNotes(object sender, RoutedEventArgs e)
    {
        if (Selected is not { } note) return;
        Copy(note.HasEnhancedNotes ? note.EnhancedNotes! : note.UserNotes);
    }

    private void OnCopyTranscript(object sender, RoutedEventArgs e) => Copy(NoteEnhancer.TranscriptText(_segments));

    private static void Copy(string text)
    {
        if (string.IsNullOrWhiteSpace(text)) return;
        try { Clipboard.SetText(text); } catch { /* clipboard busy */ }
    }

    private void OnDelete(object sender, RoutedEventArgs e)
    {
        if (Selected is not { } note || _recorder.ActiveNoteId == note.Id) return;
        var choice = MessageBox.Show(this, "The notes and transcript are deleted permanently.",
            $"Delete “{note.DisplayTitle}”?", MessageBoxButton.OKCancel, MessageBoxImage.Warning, MessageBoxResult.Cancel);
        if (choice != MessageBoxResult.OK) return;
        _saveMyNotes.Stop();
        _store.DeleteNote(note.Id);
    }

    private void OnOpenSettings(object sender, RoutedEventArgs e) => _openSettings();
}
