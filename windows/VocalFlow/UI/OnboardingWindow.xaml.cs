using System.ComponentModel;
using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using VocalFlow.Core;
using VocalFlow.Services;
using Brush = System.Windows.Media.Brush;
using Color = System.Windows.Media.Color;

namespace VocalFlow.UI;

/// <summary>
/// The window shown until the user is signed in and set up, one step at a time: welcome → sign in →
/// microphone check → a practice run → ready. Port of the macOS OnboardingFlow (Windows has no
/// Accessibility grant, and microphone access is a system privacy switch, so the mic step tests the
/// mic instead of asking). Everyone goes through it once, existing users too (like the Mac app).
/// Finishing sets <see cref="AppState.OnboardingCompleted"/>.
/// </summary>
public partial class OnboardingWindow : Window
{
    public enum Step { Welcome, SignIn, Microphone, Practice, Ready }

    private static readonly Step[] SetupSteps = { Step.Microphone, Step.Practice, Step.Ready };

    private readonly AppState _appState;
    private readonly AccountManager _account;
    private Step _step;
    private bool _wasSignedIn;

    private readonly AudioEngine _micTest = new();
    private bool _micTesting;
    private bool _micHeard;
    private double _micLevel;
    private DispatcherTimer? _micQuietTimer;
    private int _practiceStartCount;

    /// <summary>Setup is done (or an existing user signed in): the app opens its notes window.</summary>
    public event Action? Finished;

    public OnboardingWindow(AppState appState, AccountManager account, Step? start = null, string? notice = null)
    {
        InitializeComponent();
        Icon = IconFactory.AppImage();
        _appState = appState;
        _account = account;
        _wasSignedIn = account.IsSignedIn;

        SignIn.Attach(account);
        SignIn.Notice = notice;
        _account.SessionChanged += OnSessionChanged;
        _appState.PropertyChanged += OnAppStateChanged;
        Closed += (_, _) =>
        {
            StopMicTest();
            _account.SessionChanged -= OnSessionChanged;
            _appState.PropertyChanged -= OnAppStateChanged;
        };

        Go(start ?? (account.IsSignedIn ? FirstStepAfter(Step.SignIn) : Step.Welcome));
    }

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        ThemeHelper.UseDarkTitleBar(this);
    }

    /// <summary>Jump to sign-in with a short note (e.g. the hotkey was pressed signed out).</summary>
    public void ShowSignIn(string? notice)
    {
        SignIn.Notice = notice;
        if (!_account.IsSignedIn) Go(Step.SignIn);
    }

    private string Hotkey => _appState.SelectedHotkey.DisplayName();

    // MARK: - Navigation

    private bool CanGoBack => _step == Step.SignIn || _step > Step.Microphone;

    private Step FirstStepAfter(Step step)
    {
        var next = step == Step.Ready ? Step.Ready : step + 1;
        if (next == Step.SignIn && _account.IsSignedIn) next = Step.Microphone;
        return next;
    }

    private void OnNext(object sender, RoutedEventArgs e) => Advance();

    private void Advance()
    {
        if (_step == Step.Ready) Finish();
        else Go(FirstStepAfter(_step));
    }

    private void OnBackClicked(object sender, RoutedEventArgs e)
    {
        if (CanGoBack) Go(_step - 1);
    }

    private void OnFinish(object sender, RoutedEventArgs e) => Finish();

    private void Finish()
    {
        _appState.OnboardingCompleted = true;
        Finished?.Invoke();
        Close();
    }

    private void OnSessionChanged(AuthSession? session)
    {
        Dispatcher.BeginInvoke(() =>
        {
            var signedIn = session != null;
            if (signedIn == _wasSignedIn) return; // a renewed token, not a sign-in
            _wasSignedIn = signedIn;
            if (signedIn)
            {
                // Set up before: straight to the app.
                if (_appState.OnboardingCompleted) Finish();
                else Go(FirstStepAfter(Step.SignIn));
            }
            else
            {
                SignIn.Reset();
                Go(Step.Welcome);
            }
        });
    }

    private void Go(Step step)
    {
        if (_step == Step.Microphone && step != Step.Microphone) StopMicTest();
        _step = step;

        WelcomeStep.Visibility = Show(Step.Welcome);
        SignInStep.Visibility = Show(Step.SignIn);
        MicStep.Visibility = Show(Step.Microphone);
        PracticeStep.Visibility = Show(Step.Practice);
        ReadyStep.Visibility = Show(Step.Ready);
        BackButton.Visibility = CanGoBack ? Visibility.Visible : Visibility.Collapsed;
        RenderDots();

        switch (step)
        {
            case Step.SignIn:
                SignIn.Activate();
                break;
            case Step.Welcome:
                WelcomeSubtitle.Text = $"Hold {Hotkey}, speak, and AgentPanda types it into any app. Your meetings become notes.";
                break;
            case Step.Microphone:
                _micHeard = false;
                RenderMic();
                StartMicTest();
                break;
            case Step.Practice:
                _practiceStartCount = _appState.TranscriptHistory.Count;
                PracticeBox.Text = "";
                RenderPractice();
                Dispatcher.BeginInvoke(() => PracticeBox.Focus(), DispatcherPriority.Input);
                break;
            case Step.Ready:
                ReadySubtitle.Text = $"Hold {Hotkey} in any app and speak. Your notes and settings are in the AgentPanda tray menu.";
                break;
        }
    }

    private Visibility Show(Step step) => _step == step ? Visibility.Visible : Visibility.Collapsed;

    private void RenderDots()
    {
        ProgressDots.Children.Clear();
        if (!SetupSteps.Contains(_step)) return;
        foreach (var s in SetupSteps)
        {
            var current = s == _step;
            ProgressDots.Children.Add(new Border
            {
                Width = current ? 22 : 7,
                Height = 7,
                CornerRadius = new CornerRadius(3.5),
                Margin = new Thickness(3.5, 0, 3.5, 0),
                Background = current ? (Brush)FindResource("AccentBrush")
                    : s < _step ? new SolidColorBrush(Color.FromArgb(0x73, 0xFF, 0xB8, 0x00))
                    : (Brush)FindResource("ControlBorderBrush"),
            });
        }
    }

    // MARK: - Microphone check

    private void OnMicButton(object sender, RoutedEventArgs e)
    {
        if (_micHeard) Advance();
        else StartMicTest();
    }

    private void StartMicTest()
    {
        if (_micTesting) return;
        MicError.Visibility = Visibility.Collapsed;
        MicPrivacyButton.Visibility = Visibility.Collapsed;
        try
        {
            _micTest.StartCapture(_appState.SelectedAudioDeviceUid, buffer =>
            {
                var peak = PcmConverter.Peak(buffer);
                Dispatcher.BeginInvoke(() => OnMicLevel(peak));
            });
            _micTesting = true;
        }
        catch (Exception e)
        {
            Debug.WriteLine($"[setup] mic test failed: {e.Message}");
            ShowMicProblem($"AgentPanda couldn't open your microphone ({e.Message}). Check that microphone access is on for desktop apps.");
            return;
        }
        _micQuietTimer?.Stop();
        _micQuietTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(6) };
        _micQuietTimer.Tick += (_, _) =>
        {
            _micQuietTimer?.Stop();
            if (!_micHeard && _micTesting)
                ShowMicProblem("Not hearing anything yet. Check that microphone access is on for desktop apps, and that the right mic is picked in Settings → Dictation.");
        };
        _micQuietTimer.Start();
        RenderMic();
    }

    private void StopMicTest()
    {
        _micQuietTimer?.Stop();
        if (!_micTesting) return;
        _micTesting = false;
        _micTest.StopCapture();
        MicLevel.Width = 0;
    }

    private void OnMicLevel(double peak)
    {
        if (!_micTesting) return;
        // Quick rise, slow fall, so the bar is readable.
        _micLevel = Math.Max(Math.Min(1, peak * 4), _micLevel * 0.85);
        MicLevel.Width = 120 * _micLevel;
        if (!_micHeard && peak > 0.03)
        {
            _micHeard = true;
            MicError.Visibility = Visibility.Collapsed;
            MicPrivacyButton.Visibility = Visibility.Collapsed;
            RenderMic();
        }
    }

    private void ShowMicProblem(string message)
    {
        MicError.Text = message;
        MicError.Visibility = Visibility.Visible;
        MicPrivacyButton.Visibility = Visibility.Visible;
        RenderMic();
    }

    private void RenderMic()
    {
        MicTitle.Text = _micHeard ? "AgentPanda can hear you." : "Check your microphone.";
        MicSubtitle.Text = _micHeard
            ? $"AgentPanda only listens while you hold {Hotkey}. Your audio is never stored."
            : "Say a few words: the bar moves when AgentPanda hears you.";
        MicGlyph.Foreground = (Brush)FindResource(_micHeard ? "AccentBrush" : "TextPrimaryBrush");
        MicButton.Content = _micHeard ? "Continue" : _micTesting ? "Listening…" : "Test microphone";
        MicButton.IsEnabled = _micHeard || !_micTesting;
        MicSkipButton.Visibility = _micHeard ? Visibility.Collapsed : Visibility.Visible;
    }

    private void OnOpenMicPrivacy(object sender, RoutedEventArgs e)
    {
        try { Process.Start(new ProcessStartInfo("ms-settings:privacy-microphone") { UseShellExecute = true }); }
        catch { /* settings app unavailable */ }
    }

    // MARK: - Practice

    private void OnPracticeChanged(object sender, TextChangedEventArgs e) => RenderPractice();

    private void OnAppStateChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(AppState.TranscriptHistory) && _step == Step.Practice) RenderPractice();
    }

    private void RenderPractice()
    {
        var succeeded = PracticeBox.Text.Trim().Length > 0 || _appState.TranscriptHistory.Count > _practiceStartCount;
        PracticeTitle.Text = succeeded ? "Nice, that was all you." : "Try it now.";
        PracticeSubtitle.Text = $"Click the box, hold {Hotkey} and say something. Let go and AgentPanda types it.";
        PracticeHint.Visibility = PracticeBox.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        PracticeHintTitle.Text = $"↘  Click here, then hold {Hotkey}";
        PracticeCard.BorderBrush = succeeded
            ? new SolidColorBrush(Color.FromArgb(0x99, 0xFF, 0xB8, 0x00))
            : (Brush)FindResource("CardBorderBrush");
        PracticeButton.Content = succeeded ? "Continue" : "Skip for now";
        PracticeButton.Style = (Style)FindResource(succeeded ? "PillButton" : "SecondaryPillButton");
    }
}
