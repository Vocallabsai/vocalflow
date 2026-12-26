using System.Collections.Concurrent;
using System.Net;
using System.Net.Http;
using System.Net.Sockets;
using System.Net.WebSockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using VocalFlow.Core;

namespace VocalFlow.CoreTests;

/// <summary>
/// Stands in for Subspace's Hasura and AgentPanda's server: no request leaves the machine. Answers by
/// GraphQL operation name ("AuthSendOtp", …); plain REST calls are filed under "".
/// </summary>
public sealed class StubServer : HttpMessageHandler
{
    public sealed record Call(string Operation, Uri Url, Dictionary<string, string> Headers, JsonObject Body)
    {
        public JsonObject Variables => Body["variables"] as JsonObject ?? new JsonObject();
        public string? Header(string name) => Headers.TryGetValue(name.ToLowerInvariant(), out var v) ? v : null;
    }

    /// <summary>Operation name → (HTTP status, body). Unknown operations get a 500.</summary>
    public ConcurrentDictionary<string, (int Status, string Body)> Responses { get; } = new();
    private readonly ConcurrentQueue<Call> _calls = new();

    public IReadOnlyList<Call> Calls => _calls.ToList();
    public List<Call> CallsTo(string operation) => _calls.Where(c => c.Operation == operation).ToList();

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        var text = request.Content == null ? "" : await request.Content.ReadAsStringAsync(cancellationToken);
        var body = (string.IsNullOrEmpty(text) ? null : JsonNode.Parse(text) as JsonObject) ?? new JsonObject();
        var query = body["query"]?.GetValue<string>() ?? "";
        // "mutation AuthSendOtp($phone…" → "AuthSendOtp"
        var operation = query.Split(new[] { ' ', '(', '{', '\n' }, StringSplitOptions.RemoveEmptyEntries).Skip(1).FirstOrDefault() ?? "";

        var headers = new Dictionary<string, string>();
        foreach (var h in request.Headers) headers[h.Key.ToLowerInvariant()] = string.Join(",", h.Value);
        if (request.Content != null)
            foreach (var h in request.Content.Headers) headers[h.Key.ToLowerInvariant()] = string.Join(",", h.Value);
        _calls.Enqueue(new Call(operation, request.RequestUri!, headers, body));

        var (status, responseBody) = Responses.TryGetValue(operation, out var r) ? r : (500, "{}");
        return new HttpResponseMessage((HttpStatusCode)status) { Content = new StringContent(responseBody, Encoding.UTF8, "application/json") };
    }
}

public sealed class MemorySecrets : ISecretStore
{
    public readonly ConcurrentDictionary<string, string> Values = new();
    public void Store(string key, string value) => Values[key] = value;
    public string? Retrieve(string key) => Values.TryGetValue(key, out var v) ? v : null;
    public void Delete(string key) => Values.TryRemove(key, out _);
}

public sealed class MemorySettings : IKeyValueStore
{
    public readonly ConcurrentDictionary<string, string> Values = new();
    public string? GetString(string key) => Values.TryGetValue(key, out var v) ? v : null;
    public void SetString(string key, string? value)
    {
        if (value == null) Values.TryRemove(key, out _);
        else Values[key] = value;
    }
}

public static class TestTokens
{
    /// <summary>A JWT whose payload says <paramref name="exp"/>.</summary>
    public static string Jwt(long exp)
    {
        var payload = Convert.ToBase64String(Encoding.UTF8.GetBytes($"{{\"id\":\"u1\",\"exp\":{exp}}}"))
            .TrimEnd('=').Replace('+', '-').Replace('/', '_');
        return $"eyJhbGciOiJIUzI1NiJ9.{payload}.sig";
    }

    public static AuthSession Session(TimeSpan expiresIn, string token = "tok-1", string userId = "user-1",
                                      string phone = "+919876543210") => new()
    {
        AuthToken = token,
        RefreshToken = "rt-1",
        UserId = userId,
        Phone = phone,
        TokenExpiry = DateTimeOffset.UtcNow + expiresIn,
    };
}

/// <summary>
/// A local stand-in for AgentPanda's <c>/panda/listen</c> (TcpListener + a hand-made WebSocket handshake):
/// counts each connection's audio bytes and, on <c>CloseStream</c>, answers "bytes N" as a final
/// result and closes the socket, like Deepgram.
/// </summary>
public sealed class FakeListenServer : IDisposable
{
    /// <summary>
    /// Answer: the result comes on CloseStream, then the socket closes. FinalizeFirst: like Deepgram,
    /// Finalize gets the last result marked from_finalize, and the close comes late.
    /// </summary>
    public enum Mode { Answer, InterimOnly, FinalizeFirst }

    private readonly TcpListener _listener = new(IPAddress.Loopback, 0);
    private readonly CancellationTokenSource _cts = new();
    private int _handshakes;

    public TimeSpan OpenDelay { get; set; } = TimeSpan.Zero;
    public int RejectHandshakes { get; set; }
    public Mode Behaviour { get; set; } = Mode.Answer;
    public int Handshakes => Volatile.Read(ref _handshakes);
    public ConcurrentQueue<string> RequestLines { get; } = new();
    public ConcurrentQueue<string> AuthorizationHeaders { get; } = new();
    public int Port { get; }

    public FakeListenServer()
    {
        _listener.Start();
        Port = ((IPEndPoint)_listener.LocalEndpoint).Port;
        _ = AcceptLoopAsync();
    }

    public Uri BaseUri => new($"http://127.0.0.1:{Port}");

    private async Task AcceptLoopAsync()
    {
        while (!_cts.IsCancellationRequested)
        {
            TcpClient client;
            try { client = await _listener.AcceptTcpClientAsync(_cts.Token); }
            catch { return; }
            _ = Task.Run(() => ServeAsync(client));
        }
    }

    private async Task ServeAsync(TcpClient client)
    {
        using var _ = client;
        var stream = client.GetStream();
        var headers = await ReadHeadersAsync(stream);
        if (headers == null) return;
        var lines = headers.Split("\r\n");
        RequestLines.Enqueue(lines[0]);
        string? Header(string name) => lines.Skip(1)
            .Select(l => l.Split(':', 2))
            .Where(p => p.Length == 2 && p[0].Trim().Equals(name, StringComparison.OrdinalIgnoreCase))
            .Select(p => p[1].Trim()).FirstOrDefault();
        AuthorizationHeaders.Enqueue(Header("Authorization") ?? "");

        var count = Interlocked.Increment(ref _handshakes);
        if (OpenDelay > TimeSpan.Zero) await Task.Delay(OpenDelay);
        if (count <= RejectHandshakes)
        {
            await Write(stream, "HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
            return;
        }
        var accept = Convert.ToBase64String(SHA1.HashData(Encoding.ASCII.GetBytes(
            Header("Sec-WebSocket-Key") + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11")));
        await Write(stream, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" +
                            $"Sec-WebSocket-Accept: {accept}\r\n\r\n");

        using var ws = WebSocket.CreateFromStream(stream, new WebSocketCreationOptions { IsServer = true });
        var bytes = 0;
        var buffer = new byte[64 * 1024];
        try
        {
            while (ws.State == WebSocketState.Open)
            {
                var result = await ws.ReceiveAsync(buffer, _cts.Token);
                if (result.MessageType == WebSocketMessageType.Close) return;
                if (result.MessageType == WebSocketMessageType.Binary)
                {
                    bytes += result.Count;
                    continue;
                }
                var text = Encoding.UTF8.GetString(buffer, 0, result.Count);
                if (Behaviour == Mode.FinalizeFirst && text == "{\"type\":\"Finalize\"}")
                {
                    await SendText(ws, $"{{\"channel\":{{\"alternatives\":[{{\"transcript\":\"bytes {bytes}\"}}]}},\"is_final\":true,\"from_finalize\":true}}");
                    continue;
                }
                if (text != "{\"type\":\"CloseStream\"}") continue;
                if (Behaviour == Mode.FinalizeFirst)
                {
                    await Task.Delay(3000); // Deepgram's close comes after the finalized result; make it slow
                    await ws.CloseOutputAsync(WebSocketCloseStatus.NormalClosure, "", CancellationToken.None);
                    return;
                }
                if (Behaviour == Mode.Answer)
                {
                    await SendText(ws, $"{{\"channel\":{{\"alternatives\":[{{\"transcript\":\"bytes {bytes}\"}}]}},\"is_final\":true,\"speech_final\":true}}");
                    await ws.CloseOutputAsync(WebSocketCloseStatus.NormalClosure, "", CancellationToken.None);
                    await Task.Delay(200);
                    return;
                }
                await SendText(ws, "{\"channel\":{\"alternatives\":[{\"transcript\":\"a last guess\"}]},\"is_final\":false}");
            }
        }
        catch
        {
            // The client went away.
        }
    }

    private static Task SendText(WebSocket ws, string text)
        => ws.SendAsync(Encoding.UTF8.GetBytes(text), WebSocketMessageType.Text, true, CancellationToken.None);

    private static async Task Write(Stream stream, string text)
    {
        var data = Encoding.ASCII.GetBytes(text);
        await stream.WriteAsync(data);
        await stream.FlushAsync();
    }

    /// <summary>The HTTP request head, read a byte at a time so no WebSocket frame is swallowed.</summary>
    private static async Task<string?> ReadHeadersAsync(Stream stream)
    {
        var head = new StringBuilder();
        var one = new byte[1];
        while (head.Length < 16 * 1024)
        {
            if (await stream.ReadAsync(one) == 0) return null;
            head.Append((char)one[0]);
            if (head.Length >= 4 && head.ToString(head.Length - 4, 4) == "\r\n\r\n") return head.ToString(0, head.Length - 4);
        }
        return null;
    }

    public void Dispose()
    {
        _cts.Cancel();
        _listener.Stop();
    }
}
