using System.Windows;
using VocalFlow.Core;
using VocalFlow.Services;

namespace VocalFlow.UI;

/// <summary>
/// Owns AgentPanda's windows (setup / sign-in, notes, settings) so the tray, the hotkey and the windows
/// themselves open them the same way. Port of the macOS MainWindowController's commands: notes and
/// meetings need a signed-in, set-up user, otherwise the setup window shows instead
/// (<see cref="RequireSignIn"/>). Stopping a recording never needs an account. UI thread.
/// </summary>
public sealed class Shell
{
    private readonly AppState _appState;
    private readonly AccountManager _account;
    private readonly NotesStore _store;
    private readonly MeetingRecorder _recorder;
    private readonly UpdaterManager _updater;

    private OnboardingWindow? _onboarding;
    private NotesWindow? _notes;
    private SettingsWindow? _settings;
    private bool _wasSignedIn;

    /// <summary>Show a tray notification (the tray sets this).</summary>
    public Action<string, string>? Notify;

    public Shell(AppState appState, AccountManager account, NotesStore store, MeetingRecorder recorder, UpdaterManager updater)
    {
        _appState = appState;
        _account = account;
        _store = store;
        _recorder = recorder;
        _updater = updater;
        _wasSignedIn = account.IsSignedIn;
        _account.SessionChanged += session => AppState.OnUi(() => OnSessionChanged(session));
    }

    public MeetingRecorder Recorder => _recorder;

    public bool IsSetUp => _account.IsSignedIn && _appState.OnboardingCompleted;

    /// <summary>Notes and meetings are for signed-in, set-up users: otherwise show the setup window.</summary>
    public bool RequireSignIn()
    {
        if (IsSetUp) return true;
        ShowOnboarding();
        return false;
    }

    // MARK: - Windows

    public void ShowOnboarding(OnboardingWindow.Step? start = null, string? notice = null)
    {
        if (_onboarding == null)
        {
            _onboarding = new OnboardingWindow(_appState, _account, start, notice);
            _onboarding.Closed += (_, _) => _onboarding = null;
            _onboarding.Finished += () => AppState.OnUi(() => ShowNotes());
            _onboarding.Show();
        }
        else if (start == OnboardingWindow.Step.SignIn)
        {
            _onboarding.ShowSignIn(notice);
        }
        Bring(_onboarding);
    }

    /// <summary>The hotkey was pressed signed out: the sign-in form, with a short note.</summary>
    public void ShowSignIn(string? notice = null) => ShowOnboarding(OnboardingWindow.Step.SignIn, notice);

    public void ShowNotes(Guid? noteId = null)
    {
        if (!RequireSignIn()) return;
        if (_notes == null)
        {
            _notes = new NotesWindow(_appState, _store, _recorder, RequireSignIn, () => ShowSettings());
            _notes.Closed += (_, _) => _notes = null;
            _notes.Show();
        }
        if (noteId != null) _notes.Select(noteId);
        Bring(_notes);
    }

    public void ShowSettings(SettingsWindow.Section? section = null)
    {
        if (_settings == null)
        {
            _settings = new SettingsWindow(_appState, _updater, _account,
                showSignIn: () => ShowSignIn(), openNotes: () => ShowNotes());
            _settings.Closed += (_, _) => _settings = null;
            if (section is { } s) _settings.ShowSection(s);
            _settings.Show();
        }
        else if (section is { } s)
        {
            _settings.ShowSection(s);
        }
        Bring(_settings);
    }

    private static void Bring(Window window)
    {
        if (window.WindowState == WindowState.Minimized) window.WindowState = WindowState.Normal;
        window.Activate();
    }

    // MARK: - Meetings

    /// <summary>Start meeting notes in a new note, or stop the meeting in progress.</summary>
    public async void ToggleMeeting()
    {
        if (_recorder.IsRecording)
        {
            await _recorder.StopAsync();
            return;
        }
        if (_recorder.State != MeetingRecorder.RecorderState.Idle || !RequireSignIn()) return;
        var note = _store.CreateNote();
        ShowNotes(note.Id);
        _recorder.Start(note.Id);
    }

    // MARK: - Account

    private void OnSessionChanged(AuthSession? session)
    {
        var signedIn = session != null;
        if (signedIn == _wasSignedIn) return; // a renewed token
        _wasSignedIn = signedIn;
        if (signedIn) return;

        // Signed out: the notes window is for signed-in users (the onboarding window handles itself).
        _notes?.Close();
        if (_account.SignedOutReason is { } reason)
            Notify?.Invoke("AgentPanda", reason); // the session ended on its own
        else
            ShowOnboarding(OnboardingWindow.Step.Welcome);
    }
}
