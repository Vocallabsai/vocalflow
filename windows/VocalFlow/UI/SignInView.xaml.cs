using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using VocalFlow.Core;
using Brush = System.Windows.Media.Brush;

namespace VocalFlow.UI;

/// <summary>
/// Phone sign-in (port of the macOS SignInView / SignInModel): phone with a calling-code picker →
/// the 6-digit code → <see cref="AccountManager.CompleteSignIn"/>. A Cap captcha token, solved in the
/// background while the number is typed, goes with each code request.
/// </summary>
public partial class SignInView : UserControl
{
    private const int ResendAfterSeconds = 30;
    private const int CodeLength = 6;

    private AccountManager? _account;
    private CapCaptcha? _captcha;
    private bool _onCodeStep;
    private bool _submitted;
    private bool _sending;
    private bool _verifying;
    private bool _verified;
    private bool _resending;
    private string? _sendError;
    private int _secondsLeft;
    private bool _updatingText;
    private readonly DispatcherTimer _countdown = new() { Interval = TimeSpan.FromSeconds(1) };

    /// <summary>Raised after the account is signed in.</summary>
    public event Action? SignedIn;

    public SignInView()
    {
        InitializeComponent();
        CountryCombo.ItemsSource = PhoneCountries.All.Select(c => c.PickerLabel).ToList();
        CountryCombo.SelectedIndex = PhoneCountries.All.ToList().FindIndex(c => c.Iso == PhoneCountries.DefaultIso);
        _countdown.Tick += (_, _) => CountdownTick();
        Unloaded += (_, _) => _countdown.Stop();
    }

    /// <summary>Wire to the account; the captcha's web view starts loading (hidden, 1×1).</summary>
    public void Attach(AccountManager account)
    {
        _account = account;
        if (_captcha == null)
        {
            _captcha = new CapCaptcha();
            CaptchaHost.Child = _captcha.View;
        }
        Render();
    }

    /// <summary>
    /// The form is on screen: solve a captcha in the background while the number is typed (Edge
    /// throttles a hidden web view, so not before).
    /// </summary>
    public void Activate()
    {
        _captcha?.Prepare();
        Render();
        Dispatcher.BeginInvoke(() => (_onCodeStep ? CodeBox : PhoneBox).Focus(), DispatcherPriority.Input);
    }

    /// <summary>The flying bee above the title (off where the page shows its own mascot).</summary>
    public bool ShowsMascot
    {
        get => Mascot.Visibility == Visibility.Visible;
        set => Mascot.Visibility = value ? Visibility.Visible : Visibility.Collapsed;
    }

    /// <summary>A short note above the form ("Sign in to AgentPanda to dictate."), or null.</summary>
    public string? Notice { get; set; }

    /// <summary>Back to an empty phone step (e.g. after signing out).</summary>
    public void Reset()
    {
        _onCodeStep = false;
        _submitted = false;
        _sendError = null;
        _verified = false;
        _verifying = false;
        StatusText.Text = "";
        SetText(CodeBox, "");
        CodeError.Text = "";
        Render();
    }

    private PhoneCountry Country => PhoneCountries.All[Math.Max(0, CountryCombo.SelectedIndex)];
    private string Digits => PhoneBox.Text;
    private string Phone => PhoneCountries.E164(Digits, Country);
    private bool PhoneValid => PhoneCountries.Check(Digits, Country, submitting: true).Valid;
    private string Code => CodeBox.Text;
    private bool CodeComplete => Code.Length == CodeLength;

    // MARK: - Phone step

    private void OnCountryChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!IsInitialized) return;
        SetText(PhoneBox, PhoneCountries.SanitizeInput(Digits, Country));
        _sendError = null;
        Render();
    }

    private void OnPhoneChanged(object sender, TextChangedEventArgs e)
    {
        if (_updatingText) return;
        SetText(PhoneBox, PhoneCountries.SanitizeInput(PhoneBox.Text, Country));
        _sendError = null;
        Render();
    }

    private void OnPhoneKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Enter) return;
        e.Handled = true;
        _ = SubmitPhoneAsync();
    }

    private void OnContinue(object sender, RoutedEventArgs e) => _ = SubmitPhoneAsync();

    private async Task SubmitPhoneAsync()
    {
        _submitted = true;
        _sendError = null;
        if (!PhoneValid || _sending)
        {
            Render();
            return;
        }
        _sending = true;
        Render();
        var error = await SendAsync();
        _sending = false;
        if (error != null)
        {
            _sendError = error;
            Render();
            return;
        }
        SetText(CodeBox, "");
        CodeError.Text = "";
        _onCodeStep = true;
        Render();
        CodeBox.Focus();
    }

    /// <summary>null when the code went out, else what to show.</summary>
    private async Task<string?> SendAsync()
    {
        if (_account == null || _captcha == null) return "Sign-in isn't ready yet. Please try again.";
        try
        {
            var token = await _captcha.TokenAsync();
            await _account.Auth.SendOtpAsync(Phone, token);
        }
        catch (Exception e)
        {
            return e.Message;
        }
        StartCountdown();
        StatusText.Text = $"Verification code sent to {PhoneCountries.Masked(Digits, Country)}.";
        return null;
    }

    // MARK: - Code step

    private void OnCodeChanged(object sender, TextChangedEventArgs e)
    {
        if (_updatingText) return;
        var clean = PhoneCountries.SanitizeCode(CodeBox.Text, CodeLength);
        SetText(CodeBox, clean);
        CodeError.Text = "";
        Render();
        if (CodeComplete) _ = VerifyAsync();
    }

    private void OnCodeKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Enter) return;
        e.Handled = true;
        _ = VerifyAsync();
    }

    private void OnVerify(object sender, RoutedEventArgs e) => _ = VerifyAsync();

    private async Task VerifyAsync()
    {
        if (_account == null || !CodeComplete || _verifying || _verified) return;
        _verifying = true;
        CodeError.Text = "";
        Render();
        try
        {
            var session = await _account.Auth.VerifyOtpAsync(Phone, Code);
            _verifying = false;
            _verified = true;
            StatusText.Text = "Verified. Signing you in…";
            Render();
            // The short pause only shows "Verified".
            await Task.Delay(400);
            _account.CompleteSignIn(session);
            SignedIn?.Invoke();
        }
        catch (Exception e)
        {
            _verifying = false;
            CodeError.Text = e.Message;
            SetText(CodeBox, "");
            Render();
            CodeBox.Focus();
        }
    }

    private async void OnResend(object sender, RoutedEventArgs e)
    {
        if (_resending) return;
        _resending = true;
        CodeError.Text = "";
        SetText(CodeBox, "");
        Render();
        var error = await SendAsync();
        _resending = false;
        if (error != null) CodeError.Text = error;
        Render();
    }

    private void OnBack(object sender, RoutedEventArgs e)
    {
        _onCodeStep = false;
        SetText(CodeBox, "");
        CodeError.Text = "";
        StatusText.Text = "";
        Render();
        PhoneBox.Focus();
    }

    private void StartCountdown()
    {
        _secondsLeft = ResendAfterSeconds;
        _countdown.Start();
    }

    private void CountdownTick()
    {
        _secondsLeft = Math.Max(0, _secondsLeft - 1);
        if (_secondsLeft == 0) _countdown.Stop();
        Render();
    }

    // MARK: - Rendering

    private void Render()
    {
        StepLabel.Text = _onCodeStep ? "VERIFY" : "SIGN IN";
        TitleText.Text = _onCodeStep ? "Check your phone." : "Sign in to AgentPanda.";
        SubtitleText.Text = _onCodeStep ? "Enter the 6-digit code we just sent you." : "Sign in with your phone number.";

        var notice = !_onCodeStep ? (_account?.SignedOutReason ?? Notice) : null;
        NoticeText.Text = notice ?? "";
        NoticeText.Visibility = string.IsNullOrEmpty(notice) ? Visibility.Collapsed : Visibility.Visible;
        StatusText.Visibility = string.IsNullOrEmpty(StatusText.Text) ? Visibility.Collapsed : Visibility.Visible;
        StatusText.Foreground = (Brush)FindResource(_verified ? "SuccessBrush" : "TextSecondaryBrush");

        PhonePanel.Visibility = _onCodeStep ? Visibility.Collapsed : Visibility.Visible;
        CodePanel.Visibility = _onCodeStep ? Visibility.Visible : Visibility.Collapsed;

        // Phone
        PhonePlaceholder.Text = Country.Example;
        PhonePlaceholder.Visibility = Digits.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        var phoneError = PhoneCountries.Check(Digits, Country, submitting: _submitted).Error ?? _sendError;
        PhoneError.Text = phoneError ?? "";
        PhoneError.Visibility = phoneError == null ? Visibility.Collapsed : Visibility.Visible;
        PhoneBox.BorderBrush = (Brush)FindResource(phoneError != null ? "ErrorBrush" : "ControlBorderBrush");
        PhoneBox.IsEnabled = !_sending;
        CountryCombo.IsEnabled = !_sending;
        ContinueButton.IsEnabled = PhoneValid && !_sending;
        ContinueText.Text = _sending ? "Sending code…" : "Continue  →";

        // Code
        CodeError.Visibility = string.IsNullOrEmpty(CodeError.Text) ? Visibility.Collapsed : Visibility.Visible;
        CodeBox.BorderBrush = (Brush)FindResource(string.IsNullOrEmpty(CodeError.Text) ? "ControlBorderBrush" : "ErrorBrush");
        CodeBox.IsEnabled = !_verifying && !_verified;
        VerifyButton.IsEnabled = CodeComplete && !_verified && !_verifying;
        VerifyText.Text = _verifying ? "Verifying…" : _verified ? "Verified  ✓" : "Verify and continue  →";
        ChangeNumberButton.IsEnabled = !_verifying;
        BackButton.IsEnabled = !_verifying && !_verified;
        ResendCountdown.Text = $"Resend in {_secondsLeft / 60}:{_secondsLeft % 60:00}";
        ResendCountdown.Visibility = _secondsLeft > 0 ? Visibility.Visible : Visibility.Collapsed;
        ResendButton.Visibility = _secondsLeft > 0 ? Visibility.Collapsed : Visibility.Visible;
        ResendButton.Content = _resending ? "Sending…" : "↻  Resend code";
        ResendButton.IsEnabled = !_resending && !_verifying && !_verified;
    }

    private void SetText(TextBox box, string value)
    {
        if (box.Text == value) return;
        _updatingText = true;
        box.Text = value;
        box.CaretIndex = value.Length;
        _updatingText = false;
    }
}
