using System.Diagnostics;
using System.Windows;
using Microsoft.Win32;
using VocalFlow.Core;
using VocalFlow.Services;
using VocalFlow.UI;

namespace VocalFlow;

/// <summary>
/// Application entry point and composition root, mirroring the macOS AppDelegate: a tray app that
/// wires up the account, AgentPanda's server, the hotkey, meeting notes and the notes sync, then shows the
/// setup window when the user isn't signed in or set up yet.
/// </summary>
public partial class App : Application
{
    private static Mutex? _singleInstanceMutex;

    private TrayController? _tray;
    private HotkeyManager? _hotkeyManager;
    private UpdaterManager? _updater;
    private AccountManager? _account;
    private PandaNotesSync? _notesSync;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        // Single-instance guard — a second launch just exits.
        _singleInstanceMutex = new Mutex(initiallyOwned: true, "VocalFlow.SingleInstance", out bool isNew);
        if (!isNew)
        {
            Shutdown();
            return;
        }

        // Finish any pending self-update from a previous run (remove the swapped-out exe + staging).
        UpdateService.CleanupAfterUpdate();

        var state = new AppState();

        // Phone sign-in (Subspace accounts, like JetMail). Speech-to-text and AI go through AgentPanda's
        // server, signed with the account's login token.
        var account = new AccountManager(new SubspaceAuthService(), state.Credentials);
        _account = account;
        var backend = PandaBackend.Shared;
        backend.Configure(account.FreshTokenAsync);
        backend.SetSignedIn(account.IsSignedIn);
        account.SessionChanged += session => backend.SetSignedIn(session != null);
        // A blank profile name is filled in from the account's name (used in AI notes).
        account.OnNameLoaded = name => AppState.OnUi(() =>
        {
            if (string.IsNullOrWhiteSpace(state.ProfileName)) state.ProfileName = name;
        });
        Debug.WriteLine($"[panda] server: {backend.BaseUri}");

        // Meeting notes, stored only on this PC; their AI notes also go to the account's karlo_panda_notes.
        var store = NotesStore.OpenDefault();
        store.Load();
        var recorder = new MeetingRecorder(state, store);
        var notesSync = new PandaNotesSync(account, state.Settings,
            isEnabled: () => state.SyncNotesToAccount, loadNote: id => store.Note(id));
        store.NoteSaved += notesSync.NoteSaved;
        store.NotesDeleted += notesSync.NotesDeleted;
        _notesSync = notesSync;

        // At launch: renew the token if needed, load the name, send anything left from last time.
        _ = Task.Run(async () =>
        {
            await account.StartAsync();
            await notesSync.FlushAsync();
        });
        // After sleep: the same (not on a timer, so an idle tray app doesn't call the auth service all day).
        SystemEvents.PowerModeChanged += OnPowerModeChanged;

        _updater = new UpdaterManager(state);
        var shell = new Shell(state, account, store, recorder, _updater);
        _tray = new TrayController(state, _updater, shell, account);
        _hotkeyManager = new HotkeyManager(state);
        _hotkeyManager.StartListening();
        // Dictating while signed out: the sign-in window, with a short note.
        backend.SignInNeeded += () => AppState.OnUi(() => shell.ShowSignIn("Sign in to AgentPanda to dictate."));
        _updater.Start();

        if (e.Args.Contains("--settings"))
        {
            // Dev / power-user affordance: jump straight to the settings window.
            shell.ShowSettings();
        }
        else if (!account.IsSignedIn || !state.OnboardingCompleted)
        {
            // Not set up yet: welcome → sign in → microphone → practice → ready.
            shell.ShowOnboarding();
        }
        else if (e.Args.Contains("--notes"))
        {
            shell.ShowNotes();
        }
    }

    private void OnPowerModeChanged(object sender, PowerModeChangedEventArgs e)
    {
        if (e.Mode != PowerModes.Resume) return;
        var account = _account;
        var sync = _notesSync;
        _ = Task.Run(async () =>
        {
            if (account != null) await account.EnsureFreshTokenAsync();
            if (sync != null) await sync.FlushAsync();
        });
    }

    protected override void OnExit(ExitEventArgs e)
    {
        SystemEvents.PowerModeChanged -= OnPowerModeChanged;
        _hotkeyManager?.Dispose();
        _tray?.Dispose();
        _singleInstanceMutex?.Dispose();
        base.OnExit(e);
    }
}
