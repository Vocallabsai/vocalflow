using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Threading;
using VocalFlow.Core;

namespace VocalFlow.Services;

/// <summary>
/// Global push-to-talk via a low-level keyboard hook (WH_KEYBOARD_LL). Hold the configured
/// trigger key to record, release to transcribe; Esc anywhere aborts an in-progress recording.
/// Drives the full pipeline (connect → capture → close → AI Polish → inject), mirroring the macOS
/// HotkeyManager: each press is its own <see cref="DictationStream"/> through AgentPanda's server, and
/// dictation needs sign-in. The hook callback runs on the WPF UI thread; heavy work is dispatched async
/// so the callback returns immediately and never stalls system input.
/// </summary>
public sealed class HotkeyManager : IDisposable
{
    private const int WH_KEYBOARD_LL = 13;
    private const int HC_ACTION = 0;
    private const int WM_KEYDOWN = 0x0100;
    private const int WM_KEYUP = 0x0101;
    private const int WM_SYSKEYDOWN = 0x0104;
    private const int WM_SYSKEYUP = 0x0105;
    private const int VK_ESCAPE = 0x1B;

    private readonly AppState _appState;
    private readonly LowLevelKeyboardProc _proc; // kept alive to avoid GC of the delegate
    private IntPtr _hookId = IntPtr.Zero;
    private bool _triggerKeyIsDown;
    /// <summary>
    /// The latest press. An earlier one may still be finishing (server, AI Polish); only the latest
    /// one sets the recording state back to idle.
    /// </summary>
    private DictationStream? _activeStream;

    public HotkeyManager(AppState appState)
    {
        _appState = appState;
        _proc = HookCallback;
    }

    /// <summary>Safe to call more than once: a second hook would start and stop every recording twice.</summary>
    public void StartListening()
    {
        if (_hookId != IntPtr.Zero) return;
        using var process = Process.GetCurrentProcess();
        using var module = process.MainModule!;
        _hookId = SetWindowsHookEx(WH_KEYBOARD_LL, _proc, GetModuleHandle(module.ModuleName), 0);
        if (_hookId == IntPtr.Zero)
            Debug.WriteLine("[hotkey] SetWindowsHookEx failed");
    }

    private static Dispatcher Ui => Application.Current.Dispatcher;

    private IntPtr HookCallback(int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (nCode == HC_ACTION)
        {
            int vk = Marshal.ReadInt32(lParam); // KBDLLHOOKSTRUCT.vkCode is the first field
            int msg = (int)wParam;
            bool isDown = msg is WM_KEYDOWN or WM_SYSKEYDOWN;
            bool isUp = msg is WM_KEYUP or WM_SYSKEYUP;

            int triggerVk = _appState.SelectedHotkey.VirtualKey();

            if (vk == triggerVk)
            {
                if (isDown && !_triggerKeyIsDown)
                {
                    _triggerKeyIsDown = true;
                    Ui.BeginInvoke(StartRecording);
                }
                else if (isUp && _triggerKeyIsDown)
                {
                    _triggerKeyIsDown = false;
                    Ui.BeginInvoke(() => _ = StopRecordingAndTranscribeAsync());
                }
            }
            else if (isDown && vk == VK_ESCAPE)
            {
                Ui.BeginInvoke(CancelRecording);
            }
        }
        return CallNextHookEx(_hookId, nCode, wParam, lParam);
    }

    private void StartRecording()
    {
        // Speech-to-text runs on AgentPanda's server, which needs the account.
        if (!PandaBackend.Shared.IsSignedIn)
        {
            _triggerKeyIsDown = false;
            _appState.ReportError("Sign in to AgentPanda to dictate.");
            PandaBackend.Shared.RaiseSignInNeeded();
            return;
        }
        _appState.RecordingState = RecordingState.Recording;

        // Buffer from the first word; the socket (through AgentPanda's server) opens as soon as the login
        // token is in hand. A press made while the last one is still finishing gets its own stream.
        var deepgram = _appState.DeepgramService;
        var stream = deepgram.BeginSession();
        _activeStream = stream;
        _ = ConnectAsync(stream, _appState.SelectedModel, _appState.SelectedLanguage, _appState.FocusWordTerms);

        try
        {
            _appState.AudioEngine.StartCapture(
                _appState.SelectedAudioDeviceUid,
                buffer => deepgram.SendAudio(buffer, stream));
        }
        catch (Exception e)
        {
            HandleCaptureFailure(e, stream);
            return;
        }

        FeedbackSound.Play(_appState.FeedbackSoundName);
        // Never mute system audio during a meeting: that's the other people on the call.
        if (!_appState.IsMeetingActive) DelayThen(150, () => _appState.AudioMuter.Mute());
    }

    private async Task ConnectAsync(DictationStream stream, string model, string language, IReadOnlyList<string> keyterms)
    {
        var token = await PandaBackend.Shared.TokenAsync();
        if (token == null)
        {
            _appState.DeepgramService.Cancel(stream);
            _appState.ReportError("Sign in to AgentPanda to dictate.");
            return;
        }
        _appState.DeepgramService.Connect(stream, token, model, language, keyterms);
    }

    private void CancelRecording()
    {
        // Only act while actively recording — ignore Esc during transcription/idle.
        if (_appState.RecordingState.Kind != RecordingStateKind.Recording) return;
        _appState.AudioEngine.StopCapture();
        _appState.AudioMuter.Unmute();
        if (_activeStream != null) _appState.DeepgramService.Cancel(_activeStream);
        _activeStream = null;
        // Discard the in-flight press so the imminent key-up doesn't "stop" a session we just aborted.
        _triggerKeyIsDown = false;
        _appState.RecordingState = RecordingState.Idle;
    }

    private void HandleCaptureFailure(Exception error, DictationStream stream)
    {
        _appState.AudioMuter.Unmute();
        _appState.DeepgramService.Cancel(stream);
        if (ReferenceEquals(_activeStream, stream)) _activeStream = null;
        var message = $"Microphone failed: {error.Message}";
        _appState.RecordingState = RecordingState.Error(message);
        _appState.ReportError(message);
        _triggerKeyIsDown = false;
        DelayThen(4000, () =>
        {
            if (_appState.RecordingState.Kind == RecordingStateKind.Error)
                _appState.RecordingState = RecordingState.Idle;
        });
    }

    private async Task StopRecordingAndTranscribeAsync()
    {
        if (_activeStream is not { } stream || _appState.RecordingState.Kind != RecordingStateKind.Recording) return;
        _appState.RecordingState = RecordingState.Transcribing;
        _appState.AudioEngine.StopCapture();
        _appState.AudioMuter.Unmute();
        FeedbackSound.Play(_appState.FeedbackSoundName);

        // Waits for the server too: if the socket was slow to open, the words still arrive.
        string finalTranscript = await _appState.DeepgramService.CloseStreamAsync(stream);

        // A newer press may be recording by now; only the latest one owns the state.
        void FinishState()
        {
            if (!ReferenceEquals(_activeStream, stream)) return;
            _activeStream = null;
            _appState.RecordingState = RecordingState.Idle;
        }

        if (string.IsNullOrEmpty(finalTranscript))
        {
            FinishState();
            return;
        }

        var options = new LlmProcessingOptions
        {
            CodeMix = _appState.CodeMixEnabled && !string.IsNullOrEmpty(_appState.SelectedCodeMix)
                ? _appState.SelectedCodeMix : null,
            FixSpelling = _appState.CorrectionModeEnabled,
            FixGrammar = _appState.GrammarCorrectionEnabled,
            TargetLanguage = _appState.TargetLanguageEnabled && !string.IsNullOrEmpty(_appState.SelectedTargetLanguage)
                ? _appState.SelectedTargetLanguage : null,
            CustomPrompt = _appState.CustomSystemPrompt,
        };

        string? processed = null;
        if (_appState.IsLlmConfigured && options.HasAnyStep)
        {
            try
            {
                processed = await _appState.LlmService.ProcessTextAsync(finalTranscript, options);
            }
            catch (ApiException e)
            {
                // Fall back to the raw transcript so the user doesn't lose their dictation.
                _appState.ReportError($"AI Polish: {e.UserMessage}");
            }
            catch (Exception e)
            {
                _appState.ReportError($"AI Polish: {e.Message}");
            }
        }

        // Apply the focus-words dictionary deterministically as the final pass — after any LLM
        // processing — so it's the authoritative spelling/expansion override.
        string llmText = processed ?? finalTranscript;
        string typed = FocusWordsDictionary.Apply(_appState.FocusWords, llmText);
        _appState.LastTranscript = typed;
        _appState.RecordTranscript(finalTranscript, typed == finalTranscript ? null : typed);
        _appState.TextInjector.Inject(typed);
        // Watch the focused field: if the user fixes a word's spelling, learn it.
        _appState.NoteInjection(typed);
        FinishState();
    }

    private static void DelayThen(int ms, Action action)
    {
        var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(ms) };
        timer.Tick += (_, _) => { timer.Stop(); action(); };
        timer.Start();
    }

    public void Dispose()
    {
        if (_hookId != IntPtr.Zero)
        {
            UnhookWindowsHookEx(_hookId);
            _hookId = IntPtr.Zero;
        }
    }

    // MARK: - P/Invoke

    private delegate IntPtr LowLevelKeyboardProc(int nCode, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Auto)]
    private static extern IntPtr SetWindowsHookEx(int idHook, LowLevelKeyboardProc lpfn, IntPtr hMod, uint dwThreadId);

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool UnhookWindowsHookEx(IntPtr hhk);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr CallNextHookEx(IntPtr hhk, int nCode, IntPtr wParam, IntPtr lParam);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Auto)]
    private static extern IntPtr GetModuleHandle(string lpModuleName);
}
