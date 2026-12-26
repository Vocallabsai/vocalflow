using System.Diagnostics;
using System.Net.WebSockets;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Threading.Channels;
using Timer = System.Threading.Timer;

namespace VocalFlow.Core;

/// <summary>
/// One long-lived live-transcription stream for a meeting, through AgentPanda's server: one per audio source
/// (mic = "Me", system audio = "Them"). Port of the macOS MeetingTranscriber. Unlike push-to-talk
/// dictation it runs for an hour+, reports timestamped final segments, sends KeepAlives, and
/// reconnects (with a fresh login token) if the socket drops mid-meeting. Callbacks fire on
/// background threads.
/// </summary>
public sealed class MeetingTranscriber
{
    public sealed record Options(string Model, string Language, IReadOnlyList<string> Keyterms, bool Diarize = false);

    public string Label { get; }

    /// <summary>Latest interim (not yet final) text for the current utterance.</summary>
    public Action<string>? OnInterim;

    /// <summary>
    /// A finalized utterance: text, start and end seconds since the session start, and Deepgram's
    /// speaker number when diarizing (0-based, per connection).
    /// </summary>
    public Action<string, double, double, int?>? OnFinal;

    /// <summary>Connection problems worth surfacing in the UI.</summary>
    public Action<string>? OnError;

    /// <summary>Buffer up to ~30 s of 16 kHz mono Int16 audio while (re)connecting.</summary>
    private const int MaxBufferedBytes = 16_000 * 2 * 30;
    private static readonly TimeSpan FinishTimeout = TimeSpan.FromSeconds(5);

    private readonly Options _options;
    private readonly PandaBackend _backend;
    private readonly object _lock = new();

    private DateTimeOffset _sessionStart;
    /// <summary>Seconds between the session start and when the current socket began: Deepgram restarts at 0 on every connection.</summary>
    private double _connectionOffset;
    private ClientWebSocket? _ws;
    private CancellationTokenSource? _wsCts;
    private Channel<OutFrame>? _outbox;
    private bool _isOpen;
    private readonly List<byte[]> _pending = new();
    private int _pendingBytes;

    private volatile bool _isActive;
    private volatile bool _isFinishing;
    private TaskCompletionSource? _finishTcs;
    private Timer? _keepAlive;
    private int _reconnectAttempts;
    private bool _reconnectPending;
    /// <summary>
    /// Handshakes the server refused in a row (401/403). Its sign-in check also answers 401 when it
    /// can't reach the auth backend for a moment, so a meeting retries with a fresh login token before
    /// giving up; audio keeps buffering meanwhile. Reset when a socket opens. Same as the Mac.
    /// </summary>
    private int _authFailures;
    public const int MaxAuthRetries = 3;

    public MeetingTranscriber(string label, Options options, PandaBackend? backend = null)
    {
        Label = label;
        _options = options;
        _backend = backend ?? PandaBackend.Shared;
    }

    // MARK: - Lifecycle

    public void Start(DateTimeOffset sessionStart)
    {
        _sessionStart = sessionStart;
        _isActive = true;
        _isFinishing = false;
        Connect();
        _keepAlive = new Timer(_ => SendKeepAlive(), null, TimeSpan.FromSeconds(5), TimeSpan.FromSeconds(5));
    }

    /// <summary>Ask Deepgram to flush remaining audio as final results, then close. Returns once closed or after a timeout.</summary>
    public async Task FinishAsync()
    {
        if (!_isActive) return;
        _isFinishing = true;
        StopKeepAlive();
        var tcs = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        bool open;
        lock (_lock)
        {
            _finishTcs = tcs;
            open = _isOpen && _outbox != null;
            if (open) _outbox!.Writer.TryWrite(OutFrame.Text(DeepgramSocket.CloseStreamMessage));
        }
        if (!open)
        {
            CompleteFinish();
            return;
        }
        var done = await Task.WhenAny(tcs.Task, Task.Delay(FinishTimeout)).ConfigureAwait(false);
        if (done != tcs.Task) CompleteFinish();
    }

    /// <summary>Tear down immediately without waiting for final results.</summary>
    public void Cancel()
    {
        _isActive = false;
        StopKeepAlive();
        ClientWebSocket? ws;
        CancellationTokenSource? cts;
        lock (_lock)
        {
            ws = _ws;
            cts = _wsCts;
            _ws = null;
            _wsCts = null;
            _isOpen = false;
        }
        DeepgramSocket.Abort(ws, cts);
        CompleteFinish();
    }

    private void CompleteFinish()
    {
        TaskCompletionSource? tcs;
        ClientWebSocket? ws;
        CancellationTokenSource? cts;
        lock (_lock)
        {
            tcs = _finishTcs;
            _finishTcs = null;
            _isOpen = false;
            _pending.Clear();
            _pendingBytes = 0;
            if (tcs == null) return;
            ws = _ws;
            cts = _wsCts;
            _ws = null;
            _wsCts = null;
            _outbox?.Writer.TryComplete();
            _outbox = null;
        }
        _isActive = false;
        DeepgramSocket.Abort(ws, cts);
        tcs.TrySetResult();
    }

    // MARK: - Audio

    /// <summary>Accepts 16 kHz mono Int16 buffers (the format AudioEngine / SystemAudioCapture emit).</summary>
    public void Send(byte[] pcm)
    {
        if (!_isActive || _isFinishing || pcm.Length == 0) return;
        lock (_lock)
        {
            if (_isOpen && _outbox != null)
            {
                _outbox.Writer.TryWrite(OutFrame.Binary(pcm));
                return;
            }
            _pending.Add(pcm);
            _pendingBytes += pcm.Length;
            while (_pendingBytes > MaxBufferedBytes && _pending.Count > 0)
            {
                _pendingBytes -= _pending[0].Length;
                _pending.RemoveAt(0);
            }
        }
    }

    // MARK: - Connection

    /// <summary>
    /// (Re)connects through AgentPanda's server with a fresh login token: a meeting outlives one token, so
    /// every reconnect asks for it again. Audio keeps buffering meanwhile.
    /// </summary>
    private void Connect()
    {
        _ = Task.Run(async () =>
        {
            var token = await _backend.TokenAsync().ConfigureAwait(false);
            if (token == null)
            {
                Debug.WriteLine($"[meeting:{Label}] no login token; not connecting");
                OnError?.Invoke("Sign in to AgentPanda to transcribe meetings.");
                return;
            }
            // The meeting may have ended while the token was fetched.
            if (!_isActive || _isFinishing) return;
            OpenSocket(token);
        });
    }

    /// <summary>The listen URL for a meeting stream. Internal for tests.</summary>
    internal static Uri BuildUri(Uri listen, Options options)
    {
        var query = new List<(string, string)>
        {
            ("encoding", "linear16"),
            ("sample_rate", "16000"),
            ("channels", "1"),
            ("model", options.Model),
            ("language", options.Language),
            ("punctuate", "true"),
            ("smart_format", "true"),
            ("interim_results", "true"),
            // Finalize after 500 ms of silence → roughly sentence-sized segments.
            ("endpointing", "500"),
        };
        if (options.Diarize) query.Add(("diarize", "true"));
        query.AddRange(DeepgramSocket.Keyterms(options.Model, options.Language, options.Keyterms));
        return DeepgramSocket.BuildUri(listen, query);
    }

    private void OpenSocket(string token)
    {
        var uri = BuildUri(_backend.ListenUri, _options);
        var ws = DeepgramSocket.Create(token);
        var cts = new CancellationTokenSource();
        ClientWebSocket? oldWs;
        CancellationTokenSource? oldCts;
        lock (_lock)
        {
            oldWs = _ws;
            oldCts = _wsCts;
            _ws = ws;
            _wsCts = cts;
            _isOpen = false;
            _outbox?.Writer.TryComplete();
            _outbox = null;
            _connectionOffset = (DateTimeOffset.UtcNow - _sessionStart).TotalSeconds;
        }
        DeepgramSocket.Abort(oldWs, oldCts);
        Debug.WriteLine($"[meeting:{Label}] connecting");
        _ = Task.Run(() => RunAsync(ws, uri, cts));
    }

    private async Task RunAsync(ClientWebSocket ws, Uri uri, CancellationTokenSource cts)
    {
        try
        {
            using var connect = CancellationTokenSource.CreateLinkedTokenSource(cts.Token);
            connect.CancelAfter(DeepgramSocket.HandshakeTimeout);
            await ws.ConnectAsync(uri, connect.Token).ConfigureAwait(false);
        }
        catch (Exception e)
        {
            HandshakeFailed(ws, e, DeepgramSocket.StatusOf(ws));
            return;
        }

        Channel<OutFrame> outbox;
        int flushed;
        lock (_lock)
        {
            if (!ReferenceEquals(_ws, ws)) return;
            outbox = Channel.CreateUnbounded<OutFrame>(new UnboundedChannelOptions { SingleReader = true });
            foreach (var frame in _pending) outbox.Writer.TryWrite(OutFrame.Binary(frame));
            flushed = _pending.Count;
            _pending.Clear();
            _pendingBytes = 0;
            _outbox = outbox;
            _isOpen = true;
            _reconnectAttempts = 0;
            _authFailures = 0;
        }
        Debug.WriteLine($"[meeting:{Label}] open, flushed {flushed} buffered frames");

        _ = DeepgramSocket.SendLoopAsync(ws, outbox.Reader, cts.Token);
        var error = await DeepgramSocket.ReceiveLoopAsync(ws, Handle, cts.Token).ConfigureAwait(false);

        lock (_lock)
        {
            if (!ReferenceEquals(_ws, ws)) return;
            _isOpen = false;
        }
        if (_isFinishing) CompleteFinish();
        else ScheduleReconnect(DeepgramSocket.Describe(error));
    }

    private void HandshakeFailed(ClientWebSocket ws, Exception error, int? status)
    {
        lock (_lock)
        {
            if (!ReferenceEquals(_ws, ws)) return;
            _isOpen = false;
        }
        if (_isFinishing) return;
        if (status is 401 or 403)
        {
            if (Interlocked.Increment(ref _authFailures) <= MaxAuthRetries)
            {
                ScheduleReconnect($"HTTP {status} (sign-in check, retry {_authFailures} of {MaxAuthRetries})");
                return;
            }
            _isActive = false;
            StopKeepAlive();
            OnError?.Invoke("AgentPanda's transcription server rejected the session. Please sign in again.");
            return;
        }
        ScheduleReconnect(status is { } code ? $"HTTP {code}" : DeepgramSocket.Describe(error));
    }

    private void ScheduleReconnect(string reason)
    {
        if (!_isActive || _isFinishing) return;
        int attempts;
        lock (_lock)
        {
            // One drop can be reported more than once: only the first schedules a reconnect.
            if (_reconnectPending) return;
            _reconnectPending = true;
            attempts = ++_reconnectAttempts;
        }
        var delay = TimeSpan.FromSeconds(Math.Min(10, attempts));
        Debug.WriteLine($"[meeting:{Label}] stream dropped ({reason}); reconnecting in {delay.TotalSeconds}s");
        if (attempts == 3) OnError?.Invoke($"Transcription connection is unstable ({Label}). Retrying…");
        _ = Task.Delay(delay).ContinueWith(_ =>
        {
            lock (_lock) _reconnectPending = false;
            if (!_isActive || _isFinishing) return;
            Connect();
        }, TaskScheduler.Default);
    }

    /// <summary>The speaker who said most of the words (diarization), or null. A tie goes to the lower number.</summary>
    public static int? MainSpeaker(IEnumerable<int?> wordSpeakers)
    {
        var counts = new Dictionary<int, int>();
        foreach (var s in wordSpeakers)
            if (s is { } speaker) counts[speaker] = counts.GetValueOrDefault(speaker) + 1;
        if (counts.Count == 0) return null;
        return counts.OrderByDescending(kv => kv.Value).ThenBy(kv => kv.Key).First().Key;
    }

    private void Handle(string json)
    {
        LiveMessage? message;
        try { message = JsonSerializer.Deserialize<LiveMessage>(json); }
        catch { return; }
        if (message == null || (message.Type != null && message.Type != "Results")) return;
        var alternative = message.Channel?.Alternatives is { Count: > 0 } alts ? alts[0] : null;
        var transcript = (alternative?.Transcript ?? "").Trim();

        if (message.IsFinal == true)
        {
            double offset;
            lock (_lock) offset = _connectionOffset;
            var start = offset + (message.Start ?? 0);
            var end = start + (message.Duration ?? 0);
            var speaker = MainSpeaker((alternative?.Words ?? new()).Select(w => w.Speaker));
            OnInterim?.Invoke("");
            if (transcript.Length > 0) OnFinal?.Invoke(transcript, start, end, speaker);
        }
        else
        {
            OnInterim?.Invoke(transcript);
        }
    }

    // MARK: - KeepAlive

    /// <summary>
    /// Deepgram closes a stream after ~10 s without audio. Audio normally flows continuously, but a
    /// stalled device shouldn't kill an hour-long meeting.
    /// </summary>
    private void SendKeepAlive()
    {
        lock (_lock)
        {
            if (_isOpen) _outbox?.Writer.TryWrite(OutFrame.Text(DeepgramSocket.KeepAliveMessage));
        }
    }

    private void StopKeepAlive()
    {
        _keepAlive?.Dispose();
        _keepAlive = null;
    }

    private sealed class LiveMessage
    {
        [JsonPropertyName("type")] public string? Type { get; set; }
        [JsonPropertyName("channel")] public LiveChannel? Channel { get; set; }
        [JsonPropertyName("is_final")] public bool? IsFinal { get; set; }
        [JsonPropertyName("start")] public double? Start { get; set; }
        [JsonPropertyName("duration")] public double? Duration { get; set; }
    }

    private sealed class LiveChannel
    {
        [JsonPropertyName("alternatives")] public List<LiveAlternative>? Alternatives { get; set; }
    }

    private sealed class LiveAlternative
    {
        [JsonPropertyName("transcript")] public string? Transcript { get; set; }
        [JsonPropertyName("words")] public List<LiveWord>? Words { get; set; }
    }

    private sealed class LiveWord
    {
        [JsonPropertyName("speaker")] public int? Speaker { get; set; }
    }
}
