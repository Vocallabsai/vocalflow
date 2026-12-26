using VocalFlow.Core;
using Xunit;

namespace VocalFlow.CoreTests;

/// <summary>Phone rules: the same as JetMail / EazyReach and the Mac's PhoneCountriesTests.</summary>
public class PhoneCountriesTests
{
    private readonly PhoneCountry _india = PhoneCountries.Country("IN");
    private readonly PhoneCountry _us = PhoneCountries.Country("US");

    [Fact]
    public void IndiaIsTheDefault()
    {
        Assert.Equal("91", PhoneCountries.Country(PhoneCountries.DefaultIso).Dial);
        Assert.Equal("IN", PhoneCountries.Country("XX").Iso);
        Assert.Equal("🇮🇳", _india.Flag);
    }

    [Fact]
    public void CheckWhileTypingAndOnSubmit()
    {
        Assert.Null(PhoneCountries.Check("", _india).Error);
        Assert.Equal("Enter your phone number.", PhoneCountries.Check("", _india, submitting: true).Error);
        Assert.Null(PhoneCountries.Check("98765", _india).Error); // too short isn't an error while typing
        Assert.Equal("That's too short: India numbers are 10 digits.", PhoneCountries.Check("98765", _india, submitting: true).Error);
        Assert.Equal("Enter a valid India mobile number.", PhoneCountries.Check("5876543210", _india).Error);
        Assert.Equal("That's too long: India numbers are 10 digits.", PhoneCountries.Check("98765432101", _india).Error);
        Assert.True(PhoneCountries.Check("9876543210", _india, submitting: true).Valid);
        Assert.True(PhoneCountries.Check("4155550132", _us, submitting: true).Valid);
        Assert.Equal("That's too short: United Kingdom numbers are 9–10 digits.",
                     PhoneCountries.Check("41255", PhoneCountries.Country("GB"), submitting: true).Error);
    }

    [Fact]
    public void PastedNumberKeepsTheNumberNotTheCallingCode()
    {
        Assert.Equal("9876543210", PhoneCountries.SanitizeInput("+91 98765 43210", _india));
        Assert.Equal("9876543210", PhoneCountries.SanitizeInput("98765-43210", _india));
        Assert.Equal("9876543210", PhoneCountries.SanitizeInput("987654321099", _india));
    }

    [Fact]
    public void Formatting()
    {
        Assert.Equal("+919876543210", PhoneCountries.E164("9876543210", _india));
        Assert.Equal("98765 43210", PhoneCountries.FormatNational("9876543210", _india));
        Assert.Equal("415 555 0132", PhoneCountries.FormatNational("4155550132", _us));
        Assert.Equal("+91 98765 4••••", PhoneCountries.Masked("9876543210", _india));
        Assert.Equal("+91 98765 43210", PhoneCountries.DisplayE164("+919876543210"));
        Assert.Equal("+1 415 555 0132", PhoneCountries.DisplayE164("+14155550132"));
        Assert.Equal("+999", PhoneCountries.DisplayE164("+999"));
    }

    [Fact]
    public void MaskedAccountNumber()
    {
        Assert.Equal("+91 98765 4••••", PhoneCountries.MaskedE164("+919876543210"));
        // Longest calling code first: "+971…" is the UAE, not "+9…".
        Assert.Equal("+971 5012 3••••", PhoneCountries.MaskedE164("+971501234567"));
        Assert.Equal("+999", PhoneCountries.MaskedE164("+999"));
    }

    [Fact]
    public void CodeInput()
    {
        Assert.Equal("123456", PhoneCountries.SanitizeCode("12 34-56"));
        Assert.Equal("123456", PhoneCountries.SanitizeCode("1234567"));
        Assert.Equal("", PhoneCountries.SanitizeCode("abc"));
    }
}

/// <summary>The auth service against a stubbed Hasura (port of the Mac's SubspaceAuthServiceTests).</summary>
public class SubspaceAuthServiceTests
{
    private readonly StubServer _server = new();
    private readonly SubspaceAuthService _auth;

    public SubspaceAuthServiceTests()
    {
        _auth = new SubspaceAuthService(new Uri("https://auth.test/v1/graphql"), _server);
    }

    [Fact]
    public async Task SendOtpSendsPhoneCaptchaAndSourceApp()
    {
        _server.Responses["AuthSendOtp"] = (200, """{"data":{"authSendOtp":{"status":"success","request_id":"r1"}}}""");
        await _auth.SendOtpAsync("+919876543210", "cap-token");
        var call = Assert.Single(_server.Calls);
        Assert.Equal("AuthSendOtp", call.Operation);
        Assert.Equal("https://auth.test/v1/graphql", call.Url.ToString());
        Assert.Equal("+919876543210", call.Variables["phone"]!.GetValue<string>());
        Assert.Equal("cap-token", call.Variables["recaptcha_token"]!.GetValue<string>());
        Assert.Equal("AgentPanda", call.Header("X-Source-App"));
        Assert.Null(call.Header("Authorization"));
        Assert.Equal("no-store", call.Header("Cache-Control"));
        // The exact document JetMail and the Mac send.
        Assert.Equal("""
            mutation AuthSendOtp($phone: String!, $recaptcha_token: String!) {
              authSendOtp(credentials: { phone: $phone, recaptcha_token: $recaptcha_token }) { status request_id }
            }
            """, call.Body["query"]!.GetValue<string>());
    }

    [Fact]
    public async Task SendOtpShowsTheServersMessage()
    {
        _server.Responses["AuthSendOtp"] = (200, """{"errors":[{"message":"Too many OTP requests, try later"}]}""");
        var error = await Assert.ThrowsAsync<AuthException>(() => _auth.SendOtpAsync("+919876543210", "t"));
        Assert.Equal(AuthErrorCode.RateLimited, error.Code);
        Assert.Equal("Too many OTP requests, try later", error.Message);
    }

    [Fact]
    public async Task SendOtpWithoutSuccessStatusFails()
    {
        _server.Responses["AuthSendOtp"] = (200, """{"data":{"authSendOtp":{"status":"failed"}}}""");
        var error = await Assert.ThrowsAsync<AuthException>(() => _auth.SendOtpAsync("+919876543210", "t"));
        Assert.Equal("We couldn't send your code. Please try again.", error.Message);
    }

    [Fact]
    public async Task ServerErrorWithoutMessageShowsFriendlyText()
    {
        _server.Responses["AuthSendOtp"] = (502, "<html>bad gateway</html>");
        var error = await Assert.ThrowsAsync<AuthException>(() => _auth.SendOtpAsync("+919876543210", "t"));
        Assert.Equal(AuthErrorCode.Network, error.Code);
        Assert.Equal("We couldn't send your code. Check your connection and try again.", error.Message);
    }

    [Fact]
    public async Task VerifyOtpReturnsSession()
    {
        var exp = DateTimeOffset.UtcNow.AddSeconds(900).ToUnixTimeSeconds();
        var token = TestTokens.Jwt(exp);
        _server.Responses["AuthVerifyOtp"] = (200,
            """{"data":{"authVerifyOtp":{"status":"success","auth_token":"TOKEN","refresh_token":"rt1","id":"user-1"}}}""".Replace("TOKEN", token));
        var session = await _auth.VerifyOtpAsync("+919876543210", "123456");
        Assert.Equal(token, session.AuthToken);
        Assert.Equal("rt1", session.RefreshToken);
        Assert.Equal("user-1", session.UserId);
        Assert.Equal("+919876543210", session.Phone);
        Assert.Equal(exp, session.TokenExpiry.ToUnixTimeSeconds());
        var call = Assert.Single(_server.Calls);
        Assert.Equal("123456", call.Variables["otp"]!.GetValue<string>());
        Assert.Equal("AgentPanda", call.Header("X-Source-App"));
    }

    [Fact]
    public async Task WrongCode()
    {
        _server.Responses["AuthVerifyOtp"] = (200, """{"data":{"authVerifyOtp":{"status":"failed","auth_token":"","id":""}}}""");
        var error = await Assert.ThrowsAsync<AuthException>(() => _auth.VerifyOtpAsync("+919876543210", "000000"));
        Assert.Equal(AuthErrorCode.InvalidCode, error.Code);
        Assert.Equal("That code doesn't match. Check the 6 digits and try again.", error.Message);
    }

    [Fact]
    public async Task RefreshReturnsNewTokens()
    {
        _server.Responses["AuthRefreshToken"] = (200, """{"data":{"authRefreshToken":{"status":"success","auth_token":"opaque-2","refresh_token":"rt2","id":"user-1"}}}""");
        var before = DateTimeOffset.UtcNow;
        var next = await _auth.RefreshAsync("user-1", "rt1");
        Assert.Equal("opaque-2", next.AuthToken);
        Assert.Equal("rt2", next.RefreshToken);
        // An opaque token: the default 15-minute lifetime.
        Assert.InRange((next.TokenExpiry - before).TotalSeconds, 15 * 60 - 5, 15 * 60 + 5);
        var call = Assert.Single(_server.Calls);
        Assert.Equal("user-1", call.Variables["user_id"]!.GetValue<string>());
        Assert.Equal("rt1", call.Variables["refresh_token"]!.GetValue<string>());
        Assert.Null(call.Header("X-Source-App"));
    }

    [Fact]
    public async Task RefreshOfAnEndedSession()
    {
        _server.Responses["AuthRefreshToken"] = (200, """{"errors":[{"message":"Invalid refresh token"}]}""");
        await Assert.ThrowsAsync<RefreshTokenInvalidException>(() => _auth.RefreshAsync("user-1", "old"));

        _server.Responses["AuthRefreshToken"] = (200, """{"data":{"authRefreshToken":null}}""");
        await Assert.ThrowsAsync<RefreshTokenInvalidException>(() => _auth.RefreshAsync("user-1", "old"));
    }

    [Fact]
    public async Task RefreshWhileTheServerIsDownIsNotASignOut()
    {
        _server.Responses["AuthRefreshToken"] = (503, "{}");
        var error = await Record.ExceptionAsync(() => _auth.RefreshAsync("user-1", "rt1"));
        Assert.NotNull(error);
        Assert.IsNotType<RefreshTokenInvalidException>(error);
    }

    [Fact]
    public async Task FullNameSkipsPlaceholders()
    {
        _server.Responses["GetUserDetails"] = (200, """{"data":{"wGetInfoV3":{"fullname":"Priya Sharma"}}}""");
        Assert.Equal("Priya Sharma", await _auth.FetchFullNameAsync("t"));
        Assert.Equal("Bearer t", _server.Calls[0].Header("Authorization"));
        Assert.Equal("en", _server.Calls[0].Variables["lang"]!.GetValue<string>());

        _server.Responses["GetUserDetails"] = (200, """{"data":{"wGetInfoV3":{"fullname":"New User"}}}""");
        Assert.Null(await _auth.FetchFullNameAsync("t"));
    }

    [Fact]
    public async Task ExpiryLookupAndLogout()
    {
        _server.Responses["AuthIntrospectToken"] = (200, """{"data":{"authIntrospectToken":{"valid":true,"id":"u","exp":1900000000}}}""");
        Assert.Equal(1_900_000_000, (await _auth.LookupTokenExpiryAsync("tok"))?.ToUnixTimeSeconds());
        _server.Responses["Logout"] = (200, """{"data":{"logout":{"success":true}}}""");
        await _auth.RevokeAsync("rt-9");
        Assert.Equal("rt-9", _server.CallsTo("Logout").Single().Variables["refreshToken"]!.GetValue<string>());
    }

    [Fact]
    public void TokenHelpers()
    {
        var now = DateTimeOffset.FromUnixTimeSeconds(1_000_000);
        Assert.Equal(1_000_900, SubspaceAuthService.EstimatedExpiry(TestTokens.Jwt(1_000_900), now).ToUnixTimeSeconds());
        Assert.Equal(now.AddSeconds(900), SubspaceAuthService.EstimatedExpiry("not-a-jwt", now));
        Assert.Equal(AuthErrorCode.Expired, SubspaceAuthService.ErrorCode("OTP expired"));
        Assert.Equal(AuthErrorCode.InvalidCode, SubspaceAuthService.ErrorCode("Incorrect OTP"));
        Assert.Equal(AuthErrorCode.Network, SubspaceAuthService.ErrorCode("Something else"));
        Assert.True(SubspaceAuthService.IsRefreshInvalid("Refresh token revoked"));
        Assert.False(SubspaceAuthService.IsRefreshInvalid("timeout"));
        Assert.True(SubspaceAuthService.IsPlaceholderName("  user "));
        Assert.False(SubspaceAuthService.IsPlaceholderName("Asha"));
    }
}

/// <summary>The account session (port of the Mac's AccountManagerTests).</summary>
public class AccountManagerTests
{
    private readonly StubServer _server = new();
    private readonly MemorySecrets _storage = new();
    private readonly SubspaceAuthService _auth;

    public AccountManagerTests()
    {
        _auth = new SubspaceAuthService(new Uri("https://auth.test/v1/graphql"), _server);
    }

    [Fact]
    public void SignInIsStoredAndSignOutClearsIt()
    {
        var account = new AccountManager(_auth, _storage);
        Assert.False(account.IsSignedIn);

        account.CompleteSignIn(TestTokens.Session(TimeSpan.FromSeconds(900)));
        Assert.True(account.IsSignedIn);
        Assert.Equal("user-1", AccountManager.Load(_storage)?.UserId);

        account.SignOut();
        Assert.False(account.IsSignedIn);
        Assert.Null(_storage.Retrieve(AccountManager.StorageKey));
    }

    [Fact]
    public async Task AFreshTokenIsNotRenewed()
    {
        var account = new AccountManager(_auth, _storage);
        account.CompleteSignIn(TestTokens.Session(TimeSpan.FromSeconds(900)));
        Assert.Equal("tok-1", await account.FreshTokenAsync());
        Assert.Empty(_server.CallsTo("AuthRefreshToken"));
    }

    [Fact]
    public async Task AnExpiringTokenIsRenewedAndStored()
    {
        _server.Responses["AuthRefreshToken"] = (200, """{"data":{"authRefreshToken":{"auth_token":"tok-2","refresh_token":"rt-2"}}}""");
        var account = new AccountManager(_auth, _storage);
        account.CompleteSignIn(TestTokens.Session(TimeSpan.FromSeconds(30)));
        Assert.Equal("tok-2", await account.FreshTokenAsync());
        Assert.Equal("rt-2", account.Session?.RefreshToken);
        Assert.Equal("tok-2", AccountManager.Load(_storage)?.AuthToken);
    }

    [Fact]
    public async Task ConcurrentCallersShareOneRenewal()
    {
        _server.Responses["AuthRefreshToken"] = (200, """{"data":{"authRefreshToken":{"auth_token":"tok-2","refresh_token":"rt-2"}}}""");
        var account = new AccountManager(_auth, _storage);
        account.CompleteSignIn(TestTokens.Session(TimeSpan.FromSeconds(-10)));
        var tokens = await Task.WhenAll(Enumerable.Range(0, 5).Select(_ => account.FreshTokenAsync()));
        Assert.All(tokens, t => Assert.Equal("tok-2", t));
        // A refresh token works once: two renewals together would end the session.
        Assert.Single(_server.CallsTo("AuthRefreshToken"));
    }

    [Fact]
    public async Task AnEndedSessionSignsOut()
    {
        _server.Responses["AuthRefreshToken"] = (200, """{"errors":[{"message":"Refresh token expired"}]}""");
        var account = new AccountManager(_auth, _storage);
        AuthSession? lastEvent = TestTokens.Session(TimeSpan.Zero);
        account.SessionChanged += s => lastEvent = s;
        account.CompleteSignIn(TestTokens.Session(TimeSpan.FromSeconds(-10)));
        Assert.Null(await account.FreshTokenAsync());
        Assert.False(account.IsSignedIn);
        Assert.Null(lastEvent);
        Assert.Equal("Your session ended. Please sign in again.", account.SignedOutReason);
        Assert.Null(_storage.Retrieve(AccountManager.StorageKey));
    }

    [Fact]
    public async Task OfflineRefreshKeepsTheSession()
    {
        _server.Responses["AuthRefreshToken"] = (503, "{}");
        var account = new AccountManager(_auth, _storage);
        account.CompleteSignIn(TestTokens.Session(TimeSpan.FromSeconds(-10)));
        await account.FreshTokenAsync();
        Assert.True(account.IsSignedIn);
        Assert.Null(account.SignedOutReason);
    }

    [Fact]
    public async Task SignOutRevokesTheRefreshToken()
    {
        _server.Responses["Logout"] = (200, """{"data":{"logout":{"success":true}}}""");
        var account = new AccountManager(_auth, _storage);
        account.CompleteSignIn(TestTokens.Session(TimeSpan.FromSeconds(900)));
        account.SignOut();
        for (var i = 0; i < 50 && _server.CallsTo("Logout").Count == 0; i++) await Task.Delay(20);
        Assert.Equal("rt-1", _server.CallsTo("Logout").Single().Variables["refreshToken"]!.GetValue<string>());
    }

    [Fact]
    public async Task TheNameLoadsAfterSignIn()
    {
        _server.Responses["GetUserDetails"] = (200, """{"data":{"wGetInfoV3":{"fullname":"Priya Sharma"}}}""");
        var account = new AccountManager(_auth, _storage);
        var named = new TaskCompletionSource<string>();
        account.OnNameLoaded = name => named.TrySetResult(name);
        account.CompleteSignIn(TestTokens.Session(TimeSpan.FromSeconds(900)));
        Assert.Equal("Priya Sharma", await named.Task.WaitAsync(TimeSpan.FromSeconds(5)));
        Assert.Equal("Priya Sharma", account.Session?.Name);
    }

    [Fact]
    public void StoredSessionIsRestoredAtLaunch()
    {
        var first = new AccountManager(_auth, _storage);
        first.CompleteSignIn(TestTokens.Session(TimeSpan.FromSeconds(900)));
        var relaunched = new AccountManager(_auth, _storage);
        Assert.Equal("user-1", relaunched.Session?.UserId);
        Assert.Equal("+919876543210", relaunched.Session?.Phone);
    }
}
