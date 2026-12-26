using System.IO;
using System.Diagnostics;
using System.Net.WebSockets;
using System.Text;
using System.Threading.Channels;

namespace VocalFlow.Core;

/// <summary>One outgoing WebSocket frame: audio (binary) or a control message (text).</summary>
internal readonly record struct OutFrame(ReadOnlyMemory<byte> Data, bool IsText)
{
    public static OutFrame Text(string message) => new(Encoding.UTF8.GetBytes(message), true);
    public static OutFrame Binary(byte[] data) => new(data, false);
}

/// <summary>
/// Plumbing shared by dictation (<see cref="DeepgramService"/>) and meetings
/// (<see cref="MeetingTranscriber"/>): the <c>/panda/listen</c> URL, the socket, and the send / receive
/// loops. A ClientWebSocket allows one send at a time, so every frame goes through a single-reader
/// channel: whatever is written to it first is sent first.
/// </summary>
internal static class DeepgramSocket
{
    public const string CloseStreamMessage = "{\"type\":\"CloseStream\"}";
    /// <summary>
    /// Sent just before <see cref="CloseStreamMessage"/> at key-up: Deepgram marks the result for the last of
    /// the audio <c>from_finalize</c>, which is delivered at once (~0.7 s on production) instead of waiting
    /// for the socket to close (~0.5 s later).
    /// </summary>
    public const string FinalizeMessage = "{\"type\":\"Finalize\"}";
    public const string KeepAliveMessage = "{\"type\":\"KeepAlive\"}";

    /// <summary>
    /// Deepgram caps keyterm prompting at 500 tokens per request; keep well under that and avoid an
    /// oversized query string by sending at most this many terms.
    /// </summary>
    public const int MaxKeyterms = 100;

    public static readonly TimeSpan HandshakeTimeout = TimeSpan.FromSeconds(30);

    public static Uri BuildUri(Uri listen, IEnumerable<(string Name, string Value)> query)
    {
        var parts = query.Select(q => $"{Uri.EscapeDataString(q.Name)}={Uri.EscapeDataString(q.Value)}");
        return new UriBuilder(listen) { Query = string.Join("&", parts) }.Uri;
    }

    /// <summary>
    /// Keyterm prompting biases recognition toward the user's focus words. Gated strictly on Nova-3 +
    /// English (the config confirmed to accept the param): this query rides the same handshake all
    /// dictation depends on, so an unsupported param would 400 and break every recording.
    /// </summary>
    public static IEnumerable<(string, string)> Keyterms(string model, string language, IReadOnlyList<string>? keyterms)
    {
        if (keyterms == null || !model.StartsWith("nova-3", StringComparison.Ordinal) ||
            !language.StartsWith("en", StringComparison.Ordinal)) yield break;
        foreach (var term in keyterms.Take(MaxKeyterms))
        {
            var trimmed = term.Trim();
            if (trimmed.Length > 0) yield return ("keyterm", trimmed);
        }
    }

    public static ClientWebSocket Create(string token)
    {
        var ws = new ClientWebSocket();
        ws.Options.SetRequestHeader("Authorization", $"Bearer {token}");
        // Keeps the HTTP status of a refused handshake (401, 404, 503…) for the error message.
        ws.Options.CollectHttpResponseDetails = true;
        return ws;
    }

    /// <summary>The handshake's HTTP status, or null when the server never answered.</summary>
    public static int? StatusOf(ClientWebSocket ws)
    {
        try
        {
            var code = (int)ws.HttpStatusCode;
            return code == 0 ? null : code;
        }
        catch { return null; }
    }

    public static async Task SendLoopAsync(ClientWebSocket ws, ChannelReader<OutFrame> reader, CancellationToken ct)
    {
        try
        {
            await foreach (var frame in reader.ReadAllAsync(ct).ConfigureAwait(false))
            {
                await ws.SendAsync(frame.Data,
                    frame.IsText ? WebSocketMessageType.Text : WebSocketMessageType.Binary,
                    endOfMessage: true, ct).ConfigureAwait(false);
            }
        }
        catch (Exception e) when (e is OperationCanceledException or WebSocketException or ObjectDisposedException or InvalidOperationException)
        {
            // The receive loop sees the socket end and reports it.
            Debug.WriteLine($"[listen] send stopped: {e.Message}");
        }
    }

    /// <summary>Reads text messages until the server closes (returns null) or the socket fails (returns the error).</summary>
    public static async Task<Exception?> ReceiveLoopAsync(ClientWebSocket ws, Action<string> onText, CancellationToken ct)
    {
        var buffer = new byte[16 * 1024];
        using var message = new MemoryStream();
        try
        {
            while (true)
            {
                var result = await ws.ReceiveAsync(buffer.AsMemory(), ct).ConfigureAwait(false);
                if (result.MessageType == WebSocketMessageType.Close) return null;
                message.Write(buffer, 0, result.Count);
                if (!result.EndOfMessage) continue;
                if (result.MessageType == WebSocketMessageType.Text)
                    onText(Encoding.UTF8.GetString(message.GetBuffer(), 0, (int)message.Length));
                message.SetLength(0);
            }
        }
        catch (Exception e)
        {
            return e;
        }
    }

    public static void Abort(ClientWebSocket? ws, CancellationTokenSource? cts)
    {
        try { cts?.Cancel(); } catch { /* already disposed */ }
        try { ws?.Abort(); } catch { /* already gone */ }
        try { ws?.Dispose(); } catch { /* already gone */ }
    }

    /// <summary>A short reason for logs and messages ("Connection refused", "no answer").</summary>
    public static string Describe(Exception? error) => error switch
    {
        null => "closed",
        OperationCanceledException => "no answer",
        _ => error.GetBaseException().Message,
    };
}
