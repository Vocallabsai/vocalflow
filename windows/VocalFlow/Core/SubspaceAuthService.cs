using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;

namespace VocalFlow.Core;

// Phone sign-in through Subspace's auth service (goFlash), the same calls JetMail's and EazyReach's
// sign-in make (JetMail: lib/auth/goflash.ts), ported from the macOS SubspaceAuthService:
// authSendOtp (with a Cap captcha token) → authVerifyOtp → a login token plus a refresh token, then
// authRefreshToken before the login token expires and logout(refresh_token) to end the session.

/// <summary>A signed-in account.</summary>
public sealed record AuthSession
{
    [JsonPropertyName("auth_token")] public required string AuthToken { get; init; }
    /// <summary>Renews <see cref="AuthToken"/>. Each refresh token works once: refreshing returns a new one.</summary>
    [JsonPropertyName("refresh_token")] public string? RefreshToken { get; init; }
    [JsonPropertyName("user_id")] public required string UserId { get; init; }
    /// <summary>"+919876543210"</summary>
    [JsonPropertyName("phone")] public required string Phone { get; init; }
    /// <summary>When the login token expires.</summary>
    [JsonPropertyName("token_expiry")] public required DateTimeOffset TokenExpiry { get; init; }
    /// <summary>The account's name on Subspace, when it has a real one.</summary>
    [JsonPropertyName("name")] public string? Name { get; init; }
}

public enum AuthErrorCode { Expired, RateLimited, InvalidCode, Network }

/// <summary>A sign-in step that failed, with a message to show as it is.</summary>
public sealed class AuthException : Exception
{
    public AuthErrorCode Code { get; }
    public AuthException(AuthErrorCode code, string message) : base(message) => Code = code;
}

/// <summary>The session is over (refresh token invalid, expired or revoked): the user has to sign in again.</summary>
public sealed class RefreshTokenInvalidException : Exception
{
    public RefreshTokenInvalidException() : base("The session ended.") { }
}

/// <summary>A GraphQL error message, or a failed request.</summary>
public sealed class GraphQLRequestException : Exception
{
    public GraphQLRequestException(string message) : base(message) { }
}

public sealed class SubspaceAuthService
{
    /// <summary>The Subspace Hasura that JetMail and EazyReach sign in through.</summary>
    public static readonly Uri DefaultEndpoint = new("https://db.subspace.money/v1/graphql");
    /// <summary>Which app is signing in (JetMail sends "Jetmail", EazyReach "Eazyreach").</summary>
    public const string SourceApp = "AgentPanda";
    /// <summary>Assumed when the token's expiry can't be read (EazyReach and JetMail do the same).</summary>
    public static readonly TimeSpan DefaultTokenLifetime = TimeSpan.FromMinutes(15);

    private static readonly HttpClient SharedHttp = new() { Timeout = Timeout.InfiniteTimeSpan };

    private readonly Uri _endpoint;
    private readonly HttpClient _http;

    public SubspaceAuthService(Uri? endpoint = null, HttpMessageHandler? handler = null)
    {
        _endpoint = endpoint ?? DefaultEndpoint;
        _http = handler == null ? SharedHttp : new HttpClient(handler, disposeHandler: false) { Timeout = Timeout.InfiniteTimeSpan };
    }

    // MARK: - Sign-in

    /// <summary>Sends the 6-digit code to <paramref name="phone"/> ("+&lt;country code&gt;&lt;number&gt;").</summary>
    public async Task SendOtpAsync(string phone, string captchaToken)
    {
        JsonObject data;
        try
        {
            data = await GqlAsync("""
                mutation AuthSendOtp($phone: String!, $recaptcha_token: String!) {
                  authSendOtp(credentials: { phone: $phone, recaptcha_token: $recaptcha_token }) { status request_id }
                }
                """, new JsonObject { ["phone"] = phone, ["recaptcha_token"] = captchaToken }, sourceApp: true)
                .ConfigureAwait(false);
        }
        catch (Exception e) when (e is not AuthException)
        {
            throw ToAuthException(e, "We couldn't send your code. Check your connection and try again.");
        }
        var status = Str(data["authSendOtp"]?["status"]);
        if (status != "success")
            throw new AuthException(AuthErrorCode.Network, "We couldn't send your code. Please try again.");
    }

    /// <summary>Checks the code; a signed-in session when it matches.</summary>
    public async Task<AuthSession> VerifyOtpAsync(string phone, string otp)
    {
        JsonObject data;
        try
        {
            data = await GqlAsync("""
                mutation AuthVerifyOtp($phone: String!, $otp: String!) {
                  authVerifyOtp(request: { phone: $phone, otp: $otp }) { status auth_token refresh_token id deviceInfoSaved }
                }
                """, new JsonObject { ["phone"] = phone, ["otp"] = otp }, sourceApp: true).ConfigureAwait(false);
        }
        catch (Exception e) when (e is not AuthException)
        {
            throw ToAuthException(e, "Verification failed. Please try again.");
        }
        var r = data["authVerifyOtp"];
        var status = Str(r?["status"]) ?? "success";
        var token = Str(r?["auth_token"]);
        var id = Str(r?["id"]);
        if (status != "success" || string.IsNullOrEmpty(token) || string.IsNullOrEmpty(id))
            throw new AuthException(AuthErrorCode.InvalidCode, "That code doesn't match. Check the 6 digits and try again.");
        return new AuthSession
        {
            AuthToken = token,
            RefreshToken = Str(r?["refresh_token"]),
            UserId = id,
            Phone = phone,
            TokenExpiry = EstimatedExpiry(token, DateTimeOffset.UtcNow),
        };
    }

    // MARK: - Session

    /// <summary>
    /// A new login token and a new refresh token (the old one stops working). Throws
    /// <see cref="RefreshTokenInvalidException"/> when the session is over; any other exception means
    /// the server couldn't be asked (keep the session and try again later).
    /// </summary>
    public async Task<(string AuthToken, string? RefreshToken, DateTimeOffset TokenExpiry)> RefreshAsync(string userId, string refreshToken)
    {
        JsonObject data;
        try
        {
            data = await GqlAsync("""
                mutation AuthRefreshToken($refresh_token: String!, $user_id: uuid!) {
                  authRefreshToken(refresh_token: $refresh_token, user_id: $user_id) { status auth_token refresh_token id }
                }
                """, new JsonObject { ["user_id"] = userId, ["refresh_token"] = refreshToken }).ConfigureAwait(false);
        }
        catch (GraphQLRequestException e) when (IsRefreshInvalid(e.Message))
        {
            throw new RefreshTokenInvalidException();
        }
        if (data["authRefreshToken"] is not JsonObject r) throw new RefreshTokenInvalidException();
        var token = Str(r["auth_token"]);
        if (string.IsNullOrEmpty(token)) throw new GraphQLRequestException("Invalid refresh token response");
        return (token, Str(r["refresh_token"]), EstimatedExpiry(token, DateTimeOffset.UtcNow));
    }

    /// <summary>When a login token expires, from the auth service; null when it can't say.</summary>
    public async Task<DateTimeOffset?> LookupTokenExpiryAsync(string token)
    {
        try
        {
            var data = await GqlAsync("""
                query AuthIntrospectToken($token: String!) { authIntrospectToken(token: $token) { valid id exp } }
                """, new JsonObject { ["token"] = token }, token: token).ConfigureAwait(false);
            return Num(data["authIntrospectToken"]?["exp"]) is double exp && exp > 0
                ? DateTimeOffset.FromUnixTimeMilliseconds((long)(exp * 1000))
                : null;
        }
        catch
        {
            return null;
        }
    }

    /// <summary>Ends the session at the auth service (best effort, at most 5 seconds).</summary>
    public async Task RevokeAsync(string refreshToken)
    {
        try
        {
            await GqlAsync("""
                mutation Logout($refreshToken: String!) { logout(request: { refresh_token: $refreshToken }) { success message } }
                """, new JsonObject { ["refreshToken"] = refreshToken }, timeout: TimeSpan.FromSeconds(5))
                .ConfigureAwait(false);
        }
        catch
        {
            // Signing out on this PC doesn't depend on it.
        }
    }

    /// <summary>The account's Subspace name (null when it has none yet, or it can't be read).</summary>
    public async Task<string?> FetchFullNameAsync(string token)
    {
        try
        {
            var data = await GqlAsync("""
                query GetUserDetails($lang: String = "", $version: Int = 10) {
                  wGetInfoV3(request: { lang: $lang, version: $version }) { fullname }
                }
                """, new JsonObject { ["lang"] = "en", ["version"] = 10 }, token: token).ConfigureAwait(false);
            var name = Str(data["wGetInfoV3"]?["fullname"]);
            return IsPlaceholderName(name) ? null : name!.Trim();
        }
        catch
        {
            return null;
        }
    }

    // MARK: - Helpers (internal for tests)

    /// <summary>
    /// When a login token expires, as far as can be told at once: its own <c>exp</c> claim when
    /// readable, else the default lifetime. <see cref="LookupTokenExpiryAsync"/> corrects it later.
    /// </summary>
    public static DateTimeOffset EstimatedExpiry(string token, DateTimeOffset now)
    {
        if (JwtClaims(token) is { } claims && Num(claims["exp"]) is double exp && exp > 0)
            return DateTimeOffset.FromUnixTimeMilliseconds((long)(exp * 1000));
        return now + DefaultTokenLifetime;
    }

    /// <summary>The readable claims of a JWT, or null (EazyReach-style tokens keep their claims encrypted).</summary>
    public static JsonObject? JwtClaims(string token)
    {
        var parts = token.Split('.');
        if (parts.Length < 2) return null;
        var b64 = parts[1].Replace('-', '+').Replace('_', '/');
        b64 += new string('=', (4 - b64.Length % 4) % 4);
        try
        {
            var bytes = Convert.FromBase64String(b64);
            return JsonNode.Parse(bytes) as JsonObject;
        }
        catch
        {
            return null;
        }
    }

    public static AuthErrorCode ErrorCode(string message)
    {
        var m = message.ToLowerInvariant();
        if (m.Contains("expired")) return AuthErrorCode.Expired;
        if (m.Contains("too many") || m.Contains("rate") || m.Contains("limit")) return AuthErrorCode.RateLimited;
        if (m.Contains("invalid") || m.Contains("incorrect") || m.Contains("match")) return AuthErrorCode.InvalidCode;
        return AuthErrorCode.Network;
    }

    public static bool IsRefreshInvalid(string message)
    {
        var m = message.ToLowerInvariant();
        return new[] { "invalid refresh token", "refresh token not found", "refresh token expired",
                       "refresh token revoked", "session expired" }.Any(m.Contains);
    }

    /// <summary>Names an account gets before anyone types one.</summary>
    public static bool IsPlaceholderName(string? name)
    {
        var n = (name ?? "").Trim().ToLowerInvariant();
        return n.Length == 0 || n is "user" or "new user" or "jetmail user" or "eazyreach user" or "zibi user" or "agentpanda user";
    }

    /// <summary>The server's message when it gave one, else <paramref name="fallback"/> (no raw networking errors on screen).</summary>
    private static AuthException ToAuthException(Exception error, string fallback)
    {
        if (error is GraphQLRequestException g && !g.Message.StartsWith("Request failed", StringComparison.Ordinal))
            return new AuthException(ErrorCode(g.Message), g.Message);
        return new AuthException(AuthErrorCode.Network, fallback);
    }

    private async Task<JsonObject> GqlAsync(string query, JsonObject variables, string? token = null,
                                            bool sourceApp = false, TimeSpan? timeout = null)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, _endpoint);
        request.Headers.TryAddWithoutValidation("Cache-Control", "no-store");
        if (token != null) request.Headers.TryAddWithoutValidation("Authorization", $"Bearer {token}");
        if (sourceApp) request.Headers.TryAddWithoutValidation("X-Source-App", SourceApp);
        var body = new JsonObject { ["query"] = query, ["variables"] = variables };
        request.Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");

        using var cts = new CancellationTokenSource(timeout ?? TimeSpan.FromSeconds(20));
        using var response = await _http.SendAsync(request, cts.Token).ConfigureAwait(false);
        var text = await response.Content.ReadAsStringAsync(cts.Token).ConfigureAwait(false);
        var status = (int)response.StatusCode;

        JsonObject? json = null;
        try { json = JsonNode.Parse(text) as JsonObject; } catch (JsonException) { }
        if (json?["errors"] is JsonArray { Count: > 0 } errors && Str(errors[0]?["message"]) is { Length: > 0 } message)
            throw new GraphQLRequestException(message);
        if (status < 200 || status >= 300 || json?["data"] is not JsonObject data)
            throw new GraphQLRequestException($"Request failed ({status})");
        return data;
    }

    internal static string? Str(JsonNode? node)
        => node is JsonValue v && v.TryGetValue<string>(out var s) ? s : null;

    internal static double? Num(JsonNode? node)
        => node is JsonValue v && v.TryGetValue<double>(out var d) ? d : null;
}
