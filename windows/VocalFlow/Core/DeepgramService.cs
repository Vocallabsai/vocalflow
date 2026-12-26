using System.Diagnostics;
using System.Net.Http;
using System.Net.WebSockets;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Threading.Channels;

namespace VocalFlow.Core;

/// <summary>
/// One hotkey press: its socket, the audio captured before the socket opened, and its words. A new
/// press gets a new stream while the last one may still be finishing, so neither loses the other's
/// words. All state is guarded by the owning <see cref="DeepgramService"/>'s lock.
/// </summary>
public sealed class DictationStream
{
    internal Uri? RequestUri;
    internal string? Token;
    internal ClientWebSocket? Socket;
    internal CancellationTokenSource? SocketCts;
    internal Channel<OutFrame>? Outbox;
    internal int Attempts;
    internal bool IsOpen;
    /// <summary>The server couldn't be reached (after a retry), or the socket dropped mid-recording.</summary>
    internal bool GaveUp;
    internal readonly List<byte[]> PendingFrames = new();
    internal int PendingBytes;
    internal string Accumulated = "";
    internal string Interim = "";
    /// <summary>The key was released: no more audio, deliver the words once Deepgram is done.</summary>
    internal bool CloseRequested;
    internal bool Finished;
    internal TaskCompletionSource<string>? OnFinal;
    internal CancellationTokenSource? Timeout;

    internal string LiveText =>
        Accumulated.Length == 0 ? Interim : Interim.Length == 0 ? Accumulated : Accumulated + " " + Interim;
}

/// <summary>
/// Push-to-talk speech-to-text through AgentPanda's server (<c>/panda/listen</c>, passed through to Deepgram
/// live transcription), signed with the user's login token. Port of the macOS DeepgramService:
/// audio sent before the socket opens is buffered; on key release the <c>CloseStream</c> message goes
/// out after that audio; the words are delivered when the server closes the socket (or after
/// <see cref="FinishTimeout"/>, or <see cref="ConnectTimeout"/> if it never opened); a failed handshake
/// is retried once.
/// </summary>
public sealed class DeepgramService
{
    /// <summary>Audio kept while the socket opens: capped (~60 s of 16 kHz mono Int16).</summary>
    private const int MaxBufferedBytes = 16_000 * 2 * 60;

    /// <summary>One retry: a failed handshake is usually the server's sign-in check timing out.</summary>
    public const int MaxAttempts = 2;

    private static readonly TimeSpan RetryDelay = TimeSpan.FromMilliseconds(400);
    private static readonly HttpClient SharedHttp = new() { Timeout = TimeSpan.FromSeconds(30) };

    /// <summary>
    /// After the key is released and the close signal is sent. Deepgram normally sends its last words
    /// and closes within a second; this only guards against a hung socket.
    /// </summary>
    public TimeSpan FinishTimeout { get; set; } = TimeSpan.FromSeconds(5);

    /// <summary>After the key is released while the socket is still opening (token, sign-in check, retry).</summary>
    public TimeSpan ConnectTimeout { get; set; } = TimeSpan.FromSeconds(15);

    /// <summary>
    /// Fired whenever the live transcript of the latest press changes (interim or final): the running
    /// transcript including the latest interim guess. May fire on a background thread.
    /// </summary>
    public Action<string>? OnPartialTranscript;

    /// <summary>
    /// A dictation couldn't reach AgentPanda's server (even after a retry), or lost it mid-recording: a
    /// message for the user. May fire on a background thread.
    /// </summary>
    public Action<string>? OnConnectionError;

    private readonly PandaBackend _backend;
    private readonly HttpClient _http;
    private readonly object _lock = new();
    /// <summary>The latest press: the one whose live text the overlay shows.</summary>
    private DictationStream? _current;

    public DeepgramService(PandaBackend? backend = null, HttpMessageHandler? handler = null)
    {
        _backend = backend ?? PandaBackend.Shared;
        _http = handler == null ? SharedHttp : new HttpClient(handler, disposeHandler: false);
    }

    // MARK: - Dictation

    /// <summary>
    /// Starts a dictation (a key press): audio sent to the returned stream is kept until its socket
    /// opens, so capture can begin before the login token is even in hand.
    /// </summary>
    public DictationStream BeginSession()
    {
        var stream = new DictationStream();
        // The last press keeps finishing on its own (HotkeyManager closes or cancels every one).
        lock (_lock) _current = stream;
        Emit("");
        return stream;
    }

    /// <summary>
    /// Opens the stream's socket through AgentPanda's server, signed with the login token. Audio sent since
    /// <see cref="BeginSession"/> is flushed once it opens.
    /// </summary>
    public void Connect(DictationStream stream, string token, string model, string language,
                        IReadOnlyList<string>? keyterms = null)
    {
        if (string.IsNullOrEmpty(token)) { Cancel(stream); return; }

        var query = new List<(string, string)>
        {
            ("encoding", "linear16"),
            ("sample_rate", "16000"),
            ("channels", "1"),
            ("model", model),
            ("language", language),
            ("punctuate", "true"),
            ("interim_results", "true"),
        };
        query.AddRange(DeepgramSocket.Keyterms(model, language, keyterms));
        var uri = DeepgramSocket.BuildUri(_backend.ListenUri, query);

        lock (_lock)
        {
            if (stream.Finished) return; // cancelled while the token was fetched
            stream.RequestUri = uri;
            stream.Token = token;
        }
        Debug.WriteLine($"[deepgram] connecting (model={model}, language={language})");
        Open(stream);
    }

    /// <summary>Sends a captured PCM16 buffer to the stream, or keeps it until the socket opens.</summary>
    public void SendAudio(byte[] data, DictationStream stream)
    {
        if (data.Length == 0) return;
        lock (_lock)
        {
            // After the key is released nothing may follow the close signal.
            if (stream.Finished || stream.CloseRequested || stream.GaveUp) return;
            if (stream.IsOpen && stream.Outbox != null)
            {
                // Written under the lock so audio stays in order with the flush when the socket opens.
                stream.Outbox.Writer.TryWrite(OutFrame.Binary(data));
                return;
            }
            stream.PendingFrames.Add(data);
            stream.PendingBytes += data.Length;
            while (stream.PendingBytes > MaxBufferedBytes && stream.PendingFrames.Count > 0)
            {
                stream.PendingBytes -= stream.PendingFrames[0].Length;
                stream.PendingFrames.RemoveAt(0);
            }
        }
    }

    /// <summary>
    /// The key was released: returns the stream's words once Deepgram has transcribed all of its
    /// audio, including audio still buffered because the socket hasn't opened yet.
    /// </summary>
    public Task<string> CloseStreamAsync(DictationStream stream)
    {
        var tcs = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
        bool gaveUp, closeSent = false;
        lock (_lock)
        {
            if (stream.Finished) return Task.FromResult("");
            stream.OnFinal = tcs;
            stream.CloseRequested = true;
            gaveUp = stream.GaveUp;
            if (stream.IsOpen && stream.Outbox != null)
            {
                stream.Outbox.Writer.TryWrite(OutFrame.Text(DeepgramSocket.FinalizeMessage));
                stream.Outbox.Writer.TryWrite(OutFrame.Text(DeepgramSocket.CloseStreamMessage));
                closeSent = true;
            }
        }

        if (gaveUp) Finish(stream);
        // Not open yet: the close signal follows the buffered audio when it opens.
        else ScheduleTimeout(stream, closeSent ? FinishTimeout : ConnectTimeout);
        return tcs.Task;
    }

    /// <summary>Ends a dictation without its words (Esc, a mic failure, signed out). A waiting close returns "".</summary>
    public void Cancel(DictationStream stream)
    {
        Ended? ended;
        bool isCurrent;
        lock (_lock)
        {
            isCurrent = ReferenceEquals(_current, stream);
            ended = End(stream, deliver: false);
        }
        if (ended is not { } e) return;
        DeepgramSocket.Abort(e.Socket, e.Cts);
        e.Callback?.TrySetResult("");
        if (isCurrent) Emit("");
    }

    // MARK: - Socket

    private void Open(DictationStream stream)
    {
        ClientWebSocket ws;
        CancellationTokenSource cts;
        Uri uri;
        lock (_lock)
        {
            if (stream.Finished || stream.RequestUri == null || stream.Token == null) return;
            stream.Attempts++;
            stream.GaveUp = false;
            ws = DeepgramSocket.Create(stream.Token);
            cts = new CancellationTokenSource();
            stream.Socket = ws;
            stream.SocketCts = cts;
            uri = stream.RequestUri;
        }
        _ = Task.Run(() => RunSocketAsync(stream, ws, uri, cts));
    }

    private async Task RunSocketAsync(DictationStream stream, ClientWebSocket ws, Uri uri, CancellationTokenSource cts)
    {
        try
        {
            using var connect = CancellationTokenSource.CreateLinkedTokenSource(cts.Token);
            connect.CancelAfter(DeepgramSocket.HandshakeTimeout);
            await ws.ConnectAsync(uri, connect.Token).ConfigureAwait(false);
        }
        catch (Exception e)
        {
            SocketEnded(stream, ws, e, DeepgramSocket.StatusOf(ws));
            return;
        }

        Channel<OutFrame> outbox;
        bool closeNow;
        int flushed, attempt;
        lock (_lock)
        {
            // A socket already replaced (retry) or ended is dropped.
            if (!ReferenceEquals(stream.Socket, ws) || stream.Finished)
            {
                DeepgramSocket.Abort(ws, cts);
                return;
            }
            outbox = Channel.CreateUnbounded<OutFrame>(new UnboundedChannelOptions { SingleReader = true });
            // Under the lock: the buffered audio goes before anything the audio thread sends next, and
            // a key already released gets its close signal after that audio, never before.
            foreach (var frame in stream.PendingFrames) outbox.Writer.TryWrite(OutFrame.Binary(frame));
            flushed = stream.PendingFrames.Count;
            stream.PendingFrames.Clear();
            stream.PendingBytes = 0;
            stream.Outbox = outbox;
            stream.IsOpen = true;
            closeNow = stream.CloseRequested;
            if (closeNow)
            {
                outbox.Writer.TryWrite(OutFrame.Text(DeepgramSocket.FinalizeMessage));
                outbox.Writer.TryWrite(OutFrame.Text(DeepgramSocket.CloseStreamMessage));
            }
            attempt = stream.Attempts;
        }
        Debug.WriteLine($"[deepgram] opened (attempt {attempt}), flushed {flushed} buffered frames{(closeNow ? ", key already released" : "")}");
        if (closeNow) ScheduleTimeout(stream, FinishTimeout);

        _ = DeepgramSocket.SendLoopAsync(ws, outbox.Reader, cts.Token);
        var error = await DeepgramSocket.ReceiveLoopAsync(ws, text => HandleMessage(text, stream), cts.Token)
            .ConfigureAwait(false);
        SocketEnded(stream, ws, error, DeepgramSocket.StatusOf(ws));
    }

    /// <summary>
    /// The socket closed or failed (only the first report counts). Retries a handshake that failed,
    /// delivers the words if the key was already released.
    /// </summary>
    private void SocketEnded(DictationStream stream, ClientWebSocket ws, Exception? error, int? status)
    {
        bool wasOpen, retry, closeRequested;
        CancellationTokenSource? cts;
        lock (_lock)
        {
            if (!ReferenceEquals(stream.Socket, ws) || stream.Finished) return;
            wasOpen = stream.IsOpen;
            cts = stream.SocketCts;
            stream.Socket = null;
            stream.SocketCts = null;
            stream.IsOpen = false;
            stream.Outbox?.Writer.TryComplete();
            stream.Outbox = null;
            retry = !wasOpen && stream.Attempts < MaxAttempts;
            if (!retry) stream.GaveUp = true;
            closeRequested = stream.CloseRequested;
        }
        DeepgramSocket.Abort(ws, cts);

        if (retry)
        {
            Debug.WriteLine($"[deepgram] didn't open (HTTP {status ?? 0}, {DeepgramSocket.Describe(error)}); retrying");
            _ = Task.Delay(RetryDelay).ContinueWith(_ => Open(stream), TaskScheduler.Default);
            return;
        }
        if (closeRequested && wasOpen)
        {
            // The normal end: Deepgram closes the socket after its last words.
            Finish(stream);
            return;
        }
        Debug.WriteLine($"[deepgram] {(wasOpen ? "dropped" : "failed")} (HTTP {status ?? 0}): {DeepgramSocket.Describe(error)}");
        Report(ConnectionMessage(status, wasOpen, error));
        if (closeRequested) Finish(stream);
    }

    /// <summary>What to tell the user when dictation can't reach the server. Internal for tests.</summary>
    internal static string ConnectionMessage(int? status, bool opened, Exception? error)
    {
        if (opened) return "Dictation: lost the connection to AgentPanda's server. The words so far were kept.";
        return status switch
        {
            401 or 403 => "Dictation: AgentPanda's server couldn't check your sign-in. Try again in a moment.",
            404 => "Dictation: AgentPanda's server doesn't have speech-to-text yet.",
            503 => "Dictation: speech-to-text isn't set up on AgentPanda's server.",
            { } code => $"Dictation: AgentPanda's server answered {code}. Try again.",
            null => $"Dictation: couldn't reach AgentPanda's server ({DeepgramSocket.Describe(error)}).",
        };
    }

    private void HandleMessage(string json, DictationStream stream)
    {
        DeepgramResponse? response;
        try { response = JsonSerializer.Deserialize<DeepgramResponse>(json); }
        catch { return; }
        if (response?.Channel == null) return; // metadata and other non-transcript messages
        var transcript = response.Channel.Alternatives is { Count: > 0 } alts ? alts[0].Transcript ?? "" : "";

        string live;
        bool isCurrent, done;
        lock (_lock)
        {
            if (stream.Finished) return;
            if (response.IsFinal == true)
            {
                if (transcript.Length > 0)
                    stream.Accumulated += (stream.Accumulated.Length == 0 ? "" : " ") + transcript;
                // A final result supersedes any interim guess for this utterance.
                stream.Interim = "";
            }
            else
            {
                stream.Interim = transcript;
            }
            live = stream.LiveText;
            isCurrent = ReferenceEquals(_current, stream);
            // The key is up and Deepgram has transcribed the last of the audio: don't wait for the close.
            // (Not speech_final: audio flushed after a slow open can hold several utterances.)
            done = stream.CloseRequested && response.FromFinalize == true;
        }
        if (isCurrent) Emit(live);
        if (done) Finish(stream);
    }

    // MARK: - Ending

    private void ScheduleTimeout(DictationStream stream, TimeSpan after)
    {
        var cts = new CancellationTokenSource();
        lock (_lock)
        {
            if (stream.Finished) return;
            stream.Timeout?.Cancel();
            stream.Timeout = cts;
        }
        _ = Task.Delay(after, cts.Token).ContinueWith(t =>
        {
            if (t.IsCanceled) return;
            Debug.WriteLine($"[deepgram] no end from the server after {after.TotalSeconds}s; using the words so far");
            Finish(stream);
        }, TaskScheduler.Default);
    }

    /// <summary>
    /// Delivers the words to <see cref="CloseStreamAsync"/> (including a last interim guess, if the
    /// socket ended before Deepgram finalized it) and closes the socket.
    /// </summary>
    private void Finish(DictationStream stream)
    {
        Ended? ended;
        lock (_lock)
        {
            if (!stream.CloseRequested) return;
            ended = End(stream, deliver: true);
        }
        if (ended is not { } e) return;
        DeepgramSocket.Abort(e.Socket, e.Cts);
        e.Callback?.TrySetResult(e.Text);
    }

    private readonly record struct Ended(ClientWebSocket? Socket, CancellationTokenSource? Cts,
                                         TaskCompletionSource<string>? Callback, string Text);

    /// <summary>Marks the stream finished and clears it. Call with the lock held; null if it already was.</summary>
    private static Ended? End(DictationStream stream, bool deliver)
    {
        if (stream.Finished) return null;
        stream.Finished = true;
        stream.Timeout?.Cancel();
        stream.Timeout = null;
        var text = deliver ? stream.LiveText : "";
        var callback = stream.OnFinal;
        stream.OnFinal = null;
        var socket = stream.Socket;
        var cts = stream.SocketCts;
        stream.Socket = null;
        stream.SocketCts = null;
        stream.IsOpen = false;
        stream.Outbox?.Writer.TryComplete();
        stream.Outbox = null;
        stream.PendingFrames.Clear();
        stream.PendingBytes = 0;
        return new Ended(socket, cts, callback, text);
    }

    private void Emit(string text) => OnPartialTranscript?.Invoke(text);

    private void Report(string message) => OnConnectionError?.Invoke(message);

    // MARK: - Models

    /// <summary>Deepgram's streaming models, through AgentPanda's server (<c>/panda/models</c>).</summary>
    public async Task<IReadOnlyList<DeepgramModel>> FetchModelsAsync()
    {
        var token = await _backend.TokenAsync().ConfigureAwait(false) ?? throw ApiException.SignedOut();

        using var request = new HttpRequestMessage(HttpMethod.Get, _backend.ModelsUri);
        request.Headers.TryAddWithoutValidation("Authorization", $"Bearer {token}");

        HttpResponseMessage response;
        string body;
        try
        {
            response = await _http.SendAsync(request).ConfigureAwait(false);
            body = await response.Content.ReadAsStringAsync().ConfigureAwait(false);
        }
        catch (Exception e)
        {
            throw ApiException.Network(e.Message);
        }
        using (response)
        {
            if (!response.IsSuccessStatusCode)
                throw ApiException.Http((int)response.StatusCode, body);
        }
        return ParseModels(body);
    }

    /// <summary>Groups Deepgram's /v1/models entries by canonical name; streaming models only. Internal for tests.</summary>
    internal static IReadOnlyList<DeepgramModel> ParseModels(string body)
    {
        ModelsResponse? root;
        try { root = JsonSerializer.Deserialize<ModelsResponse>(body); }
        catch { throw ApiException.Decoding(); }
        if (root == null) throw ApiException.Decoding();

        var streamingSupport = new Dictionary<string, bool>();
        var displayNames = new Dictionary<string, string>();
        var languageMap = new Dictionary<string, List<string>>();

        foreach (var m in root.Stt ?? new())
        {
            var canonical = m.CanonicalName;
            if (string.IsNullOrEmpty(canonical)) continue;
            streamingSupport[canonical] = streamingSupport.GetValueOrDefault(canonical) || (m.Streaming ?? false);
            if (!displayNames.ContainsKey(canonical)) displayNames[canonical] = m.Name ?? canonical;
            var existing = languageMap.GetValueOrDefault(canonical) ?? new();
            foreach (var lang in m.Languages ?? new())
                if (!existing.Contains(lang)) existing.Add(lang);
            languageMap[canonical] = existing;
        }

        return streamingSupport
            .Where(kv => kv.Value)
            .Select(kv =>
            {
                var canonical = kv.Key;
                var langs = (languageMap.GetValueOrDefault(canonical) ?? new()).OrderBy(x => x, StringComparer.Ordinal).ToList();
                // "multi" (code-switching) isn't listed by the API for the nova-2 / nova-3 families.
                if (canonical.StartsWith("nova-2", StringComparison.Ordinal) || canonical.StartsWith("nova-3", StringComparison.Ordinal))
                    langs.Add("multi");
                return new DeepgramModel(canonical, displayNames.GetValueOrDefault(canonical) ?? canonical, langs);
            })
            .OrderBy(m => m.CanonicalName, StringComparer.Ordinal)
            .ToList();
    }

    // MARK: - Response DTOs

    private sealed class DeepgramResponse
    {
        [JsonPropertyName("channel")] public DeepgramChannel? Channel { get; set; }
        [JsonPropertyName("is_final")] public bool? IsFinal { get; set; }
        [JsonPropertyName("speech_final")] public bool? SpeechFinal { get; set; }
        [JsonPropertyName("from_finalize")] public bool? FromFinalize { get; set; }
    }

    private sealed class DeepgramChannel
    {
        [JsonPropertyName("alternatives")] public List<DeepgramAlternative>? Alternatives { get; set; }
    }

    private sealed class DeepgramAlternative
    {
        [JsonPropertyName("transcript")] public string? Transcript { get; set; }
    }

    private sealed class ModelsResponse
    {
        [JsonPropertyName("stt")] public List<ModelEntry>? Stt { get; set; }
    }

    private sealed class ModelEntry
    {
        [JsonPropertyName("name")] public string? Name { get; set; }
        [JsonPropertyName("canonical_name")] public string? CanonicalName { get; set; }
        [JsonPropertyName("streaming")] public bool? Streaming { get; set; }
        [JsonPropertyName("languages")] public List<string>? Languages { get; set; }
    }
}
