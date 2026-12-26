using System.Diagnostics;
using System.Text.Json;

namespace VocalFlow.Core;

/// <summary>
/// The signed-in AgentPanda account (Subspace phone sign-in, the same accounts as JetMail and EazyReach).
/// Port of the macOS AccountManager. The session is stored with the DPAPI credential store. The login
/// token lives ~15 minutes; it is renewed when something asks for it (<see cref="FreshTokenAsync"/>),
/// at launch (<see cref="StartAsync"/>) and when the PC resumes from sleep (the app calls
/// <see cref="EnsureFreshTokenAsync"/>): not on a timer, so an idle tray app doesn't call the auth
/// service all day.
/// </summary>
public sealed class AccountManager
{
    public const string StorageKey = "subspace_session";
    /// <summary>Renew the login token this long before it expires.</summary>
    private static readonly TimeSpan RefreshMargin = TimeSpan.FromSeconds(60);

    public SubspaceAuthService Auth { get; }

    /// <summary>Raised (on any thread) after the session changes: signed in, renewed, named, signed out.</summary>
    public event Action<AuthSession?>? SessionChanged;

    /// <summary>Called with the account's Subspace name once it is known (any thread).</summary>
    public Action<string>? OnNameLoaded;

    private readonly ISecretStore _storage;
    private readonly object _gate = new();
    private AuthSession? _session;
    private string? _signedOutReason;
    private Task? _refreshing;

    public AccountManager(SubspaceAuthService auth, ISecretStore storage)
    {
        Auth = auth;
        _storage = storage;
        _session = Load(storage);
    }

    public AuthSession? Session
    {
        get { lock (_gate) return _session; }
    }

    public bool IsSignedIn => Session != null;

    /// <summary>Why the account was signed out without the user asking (shown on the sign-in form).</summary>
    public string? SignedOutReason
    {
        get { lock (_gate) return _signedOutReason; }
        set { lock (_gate) _signedOutReason = value; }
    }

    /// <summary>At launch: renew the stored token if it's about to expire, and load the account's name.</summary>
    public async Task StartAsync()
    {
        if (!IsSignedIn) return;
        await EnsureFreshTokenAsync().ConfigureAwait(false);
        await LoadNameAsync().ConfigureAwait(false);
    }

    // MARK: - Sign in / out

    /// <summary>Signs in with a verified session; the name and the exact token expiry load in the background.</summary>
    public void CompleteSignIn(AuthSession session)
    {
        SignedOutReason = null;
        SetSession(session);
        _ = Task.Run(async () =>
        {
            await CorrectExpiryAsync(session.AuthToken).ConfigureAwait(false);
            await LoadNameAsync().ConfigureAwait(false);
        });
    }

    public void SignOut()
    {
        var refreshToken = Session?.RefreshToken;
        if (refreshToken != null) _ = Task.Run(() => Auth.RevokeAsync(refreshToken));
        lock (_gate) _refreshing = null;
        SetSession(null);
    }

    // MARK: - Token

    /// <summary>The login token, renewed first when it is about to expire; null when signed out.</summary>
    public async Task<string?> FreshTokenAsync()
    {
        await EnsureFreshTokenAsync().ConfigureAwait(false);
        return Session?.AuthToken;
    }

    /// <summary>Renews the login token when it expires within a minute (or now, with <paramref name="force"/>).</summary>
    public async Task EnsureFreshTokenAsync(bool force = false)
    {
        Task task;
        lock (_gate)
        {
            var current = _session;
            if (current?.RefreshToken is not { } refreshToken) return;
            if (!force && current.TokenExpiry - DateTimeOffset.UtcNow > RefreshMargin) return;
            // One renewal at a time: a refresh token works once, so two together would end the session.
            task = _refreshing ??= Task.Run(() => RefreshAsync(current, refreshToken));
        }
        try
        {
            await task.ConfigureAwait(false);
        }
        finally
        {
            lock (_gate) { if (ReferenceEquals(_refreshing, task)) _refreshing = null; }
        }
    }

    private async Task RefreshAsync(AuthSession current, string refreshToken)
    {
        try
        {
            var next = await Auth.RefreshAsync(current.UserId, refreshToken).ConfigureAwait(false);
            AuthSession? updated;
            lock (_gate)
            {
                // Signed out or replaced meanwhile.
                if (_session == null || _session.AuthToken != current.AuthToken) return;
                updated = _session with
                {
                    AuthToken = next.AuthToken,
                    RefreshToken = next.RefreshToken ?? refreshToken,
                    TokenExpiry = next.TokenExpiry,
                };
            }
            SetSession(updated);
            await CorrectExpiryAsync(next.AuthToken).ConfigureAwait(false);
        }
        catch (RefreshTokenInvalidException)
        {
            lock (_gate)
            {
                if (_session?.AuthToken != current.AuthToken) return;
                _signedOutReason = "Your session ended. Please sign in again.";
            }
            Debug.WriteLine("[auth] session ended, signing out");
            SetSession(null);
        }
        catch (Exception e)
        {
            // Offline or the auth service is down: keep the session and try again next time.
            Debug.WriteLine($"[auth] token refresh failed, will retry: {e.Message}");
        }
    }

    /// <summary>Replaces the estimated expiry with the auth service's.</summary>
    private async Task CorrectExpiryAsync(string token)
    {
        var exp = await Auth.LookupTokenExpiryAsync(token).ConfigureAwait(false);
        if (exp is not { } expiry) return;
        AuthSession? updated;
        lock (_gate)
        {
            if (_session == null || _session.AuthToken != token || _session.TokenExpiry == expiry) return;
            updated = _session with { TokenExpiry = expiry };
        }
        SetSession(updated);
    }

    private async Task LoadNameAsync()
    {
        var token = await FreshTokenAsync().ConfigureAwait(false);
        if (token == null) return;
        var name = await Auth.FetchFullNameAsync(token).ConfigureAwait(false);
        if (name == null) return;
        AuthSession? updated = null;
        lock (_gate)
        {
            if (_session == null || _session.AuthToken != token) return;
            if (_session.Name != name) updated = _session with { Name = name };
        }
        if (updated != null) SetSession(updated);
        OnNameLoaded?.Invoke(name);
    }

    // MARK: - Storage

    private void SetSession(AuthSession? session)
    {
        lock (_gate)
        {
            _session = session;
            if (session != null) _storage.Store(StorageKey, JsonSerializer.Serialize(session));
            else _storage.Delete(StorageKey);
        }
        SessionChanged?.Invoke(session);
    }

    public static AuthSession? Load(ISecretStore storage)
    {
        var json = storage.Retrieve(StorageKey);
        if (string.IsNullOrEmpty(json)) return null;
        try { return JsonSerializer.Deserialize<AuthSession>(json); }
        catch { return null; }
    }
}
