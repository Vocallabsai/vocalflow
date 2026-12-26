namespace VocalFlow.Core;

/// <summary>
/// Where AgentPanda's speech-to-text and AI run: the superduperfast server, which holds the Deepgram and
/// OpenRouter keys. Requests are signed with the user's Subspace login token, so users never enter
/// API keys. Port of the macOS PandaBackend.
///
/// - <c>GET  /panda/listen</c>  WebSocket, passed through to Deepgram live transcription (same query params)
/// - <c>POST /panda/polish</c>  OpenAI-style chat completions (the server picks the model)
/// - <c>GET  /panda/models</c>  Deepgram's model list
///
/// The address is <see cref="DefaultBaseUrl"/>; the <c>PANDA_BACKEND_URL</c> environment variable points
/// it at another server (plain http only for localhost / 127.0.0.1).
/// </summary>
public sealed class PandaBackend
{
    public const string DefaultBaseUrl = "https://superapi.subspace.money";
    public const string EnvironmentVariable = "PANDA_BACKEND_URL";

    public static PandaBackend Shared { get; } = new(ConfiguredBaseUri());

    /// <summary>Something needs the account while signed out (e.g. the dictation hotkey): show sign-in.</summary>
    public event Action? SignInNeeded;

    public Uri BaseUri { get; }

    private readonly object _lock = new();
    private Func<Task<string?>>? _tokenSource;
    private bool _signedIn;

    public PandaBackend(Uri baseUri) => BaseUri = baseUri;

    /// <summary>The <c>PANDA_BACKEND_URL</c> override when it is valid, else production.</summary>
    public static Uri ConfiguredBaseUri()
        => ParseBaseUrl(Environment.GetEnvironmentVariable(EnvironmentVariable)) ?? new Uri(DefaultBaseUrl);

    /// <summary>
    /// A usable server address, or null: https anywhere, plain http only on this machine
    /// (localhost, 127.0.0.1, [::1]) so a typo can't send the login token in the clear.
    /// </summary>
    public static Uri? ParseBaseUrl(string? raw)
    {
        var text = raw?.Trim();
        if (string.IsNullOrEmpty(text)) return null;
        if (!Uri.TryCreate(text, UriKind.Absolute, out var uri) || string.IsNullOrEmpty(uri.Host)) return null;
        if (uri.Scheme == Uri.UriSchemeHttps) return uri;
        if (uri.Scheme == Uri.UriSchemeHttp && uri.Host is "localhost" or "127.0.0.1" or "[::1]") return uri;
        return null;
    }

    // MARK: - Session

    /// <summary>Set at launch: returns the signed-in user's login token (renewed if about to expire).</summary>
    public void Configure(Func<Task<string?>> tokenSource)
    {
        lock (_lock) _tokenSource = tokenSource;
    }

    /// <summary>Kept in step with the account, for code that must decide synchronously (the hotkey).</summary>
    public void SetSignedIn(bool value)
    {
        lock (_lock) _signedIn = value;
    }

    public bool IsSignedIn
    {
        get { lock (_lock) return _signedIn; }
    }

    /// <summary>The login token to send, or null when signed out.</summary>
    public async Task<string?> TokenAsync()
    {
        Func<Task<string?>>? source;
        lock (_lock) source = _tokenSource;
        if (source == null) return null;
        var token = await source().ConfigureAwait(false);
        return string.IsNullOrEmpty(token) ? null : token;
    }

    public void RaiseSignInNeeded() => SignInNeeded?.Invoke();

    // MARK: - Routes

    public Uri ListenUri
    {
        get
        {
            var b = new UriBuilder(Route("panda/listen"));
            b.Scheme = b.Scheme == Uri.UriSchemeHttps ? "wss" : "ws";
            return b.Uri;
        }
    }

    public Uri PolishUri => Route("panda/polish");
    public Uri ModelsUri => Route("panda/models");

    private Uri Route(string path)
    {
        var basePath = BaseUri.AbsolutePath.TrimEnd('/');
        return new UriBuilder(BaseUri) { Path = basePath + "/" + path, Query = "" }.Uri;
    }
}
