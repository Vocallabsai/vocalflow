import XCTest
@testable import VocalFlow

// MARK: - Phone rules (same as JetMail / EazyReach)

final class PhoneCountriesTests: XCTestCase {
    private let india = PhoneCountries.country(iso: "IN")
    private let us = PhoneCountries.country(iso: "US")

    func testIndiaIsTheDefault() {
        XCTAssertEqual(PhoneCountries.country(iso: PhoneCountries.defaultISO).dial, "91")
        XCTAssertEqual(PhoneCountries.country(iso: "XX").iso, "IN")
        XCTAssertEqual(india.flag, "🇮🇳")
    }

    func testCheckWhileTypingAndOnSubmit() {
        XCTAssertNil(PhoneCountries.check("", india).error)
        XCTAssertEqual(PhoneCountries.check("", india, submitting: true).error, "Enter your phone number.")
        XCTAssertNil(PhoneCountries.check("98765", india).error, "too short isn't an error while typing")
        XCTAssertEqual(PhoneCountries.check("98765", india, submitting: true).error,
                       "That's too short: India numbers are 10 digits.")
        XCTAssertEqual(PhoneCountries.check("5876543210", india).error, "Enter a valid India mobile number.")
        XCTAssertEqual(PhoneCountries.check("98765432101", india).error,
                       "That's too long: India numbers are 10 digits.")
        XCTAssertTrue(PhoneCountries.check("9876543210", india, submitting: true).valid)
        XCTAssertTrue(PhoneCountries.check("4155550132", us, submitting: true).valid)
        XCTAssertEqual(PhoneCountries.check("41255", PhoneCountries.country(iso: "GB"), submitting: true).error,
                       "That's too short: United Kingdom numbers are 9–10 digits.")
    }

    func testPastedNumberKeepsTheNumberNotTheCallingCode() {
        XCTAssertEqual(PhoneCountries.sanitizeInput("+91 98765 43210", india), "9876543210")
        XCTAssertEqual(PhoneCountries.sanitizeInput("98765-43210", india), "9876543210")
        XCTAssertEqual(PhoneCountries.sanitizeInput("987654321099", india), "9876543210")
    }

    func testFormatting() {
        XCTAssertEqual(PhoneCountries.e164("9876543210", india), "+919876543210")
        XCTAssertEqual(PhoneCountries.formatNational("9876543210", india), "98765 43210")
        XCTAssertEqual(PhoneCountries.formatNational("4155550132", us), "415 555 0132")
        XCTAssertEqual(PhoneCountries.masked("9876543210", india), "+91 98765 4••••")
        XCTAssertEqual(PhoneCountries.displayE164("+919876543210"), "+91 98765 43210")
        XCTAssertEqual(PhoneCountries.displayE164("+14155550132"), "+1 415 555 0132")
        XCTAssertEqual(PhoneCountries.displayE164("+999"), "+999")
    }

    func testCodeInput() {
        XCTAssertEqual(PhoneCountries.sanitizeCode("12 34-56"), "123456")
        XCTAssertEqual(PhoneCountries.sanitizeCode("1234567"), "123456")
        XCTAssertEqual(PhoneCountries.sanitizeCode("abc"), "")
    }
}

// MARK: - Auth service (against a stubbed server)

final class StubAuthServer: URLProtocol {
    struct Call {
        let operation: String
        let headers: [String: String]
        let variables: [String: Any]
        let body: [String: Any]
        let url: URL?
    }

    /// Operation name ("AuthSendOtp", …) → (HTTP status, JSON body).
    nonisolated(unsafe) static var responses: [String: (Int, String)] = [:]
    nonisolated(unsafe) static var calls: [Call] = []

    static func reset() {
        responses = [:]
        calls = []
    }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubAuthServer.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = Self.body(of: request)
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let query = json["query"] as? String ?? ""
        let operation = query.components(separatedBy: CharacterSet(charactersIn: " ({\n"))
            .filter { !$0.isEmpty }.dropFirst().first ?? ""
        Self.calls.append(Call(operation: operation, headers: request.allHTTPHeaderFields ?? [:],
                               variables: json["variables"] as? [String: Any] ?? [:], body: json, url: request.url))
        let (status, responseBody) = Self.responses[operation] ?? (500, "{}")
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(responseBody.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    /// URLSession moves the body of a protocol-handled request into a stream.
    private static func body(of request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}

/// A JWT whose payload says `exp`.
func makeJWT(exp: TimeInterval) -> String {
    let payload = Data("{\"id\":\"u1\",\"exp\":\(Int(exp))}".utf8).base64EncodedString()
        .replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
    return "eyJhbGciOiJIUzI1NiJ9.\(payload).sig"
}

final class SubspaceAuthServiceTests: XCTestCase {
    private var auth: SubspaceAuthService!

    override func setUp() {
        StubAuthServer.reset()
        auth = SubspaceAuthService(endpoint: URL(string: "https://auth.test/v1/graphql")!,
                                   session: StubAuthServer.session())
    }

    func testSendOtpSendsPhoneCaptchaAndSourceApp() async throws {
        StubAuthServer.responses["AuthSendOtp"] = (200, #"{"data":{"authSendOtp":{"status":"success","request_id":"r1"}}}"#)
        try await auth.sendOtp(phone: "+919876543210", captchaToken: "cap-token")
        let call = try XCTUnwrap(StubAuthServer.calls.first)
        XCTAssertEqual(call.operation, "AuthSendOtp")
        XCTAssertEqual(call.variables["phone"] as? String, "+919876543210")
        XCTAssertEqual(call.variables["recaptcha_token"] as? String, "cap-token")
        XCTAssertEqual(call.headers["X-Source-App"], "AgentPanda")
        XCTAssertNil(call.headers["Authorization"])
    }

    func testSendOtpShowsTheServersMessage() async {
        StubAuthServer.responses["AuthSendOtp"] = (200, #"{"errors":[{"message":"Too many OTP requests, try later"}]}"#)
        do {
            try await auth.sendOtp(phone: "+919876543210", captchaToken: "t")
            XCTFail("expected an error")
        } catch let error as AuthError {
            XCTAssertEqual(error.code, .rateLimited)
            XCTAssertEqual(error.message, "Too many OTP requests, try later")
        } catch { XCTFail("unexpected \(error)") }
    }

    func testSendOtpWithoutSuccessStatusFails() async {
        StubAuthServer.responses["AuthSendOtp"] = (200, #"{"data":{"authSendOtp":{"status":"failed"}}}"#)
        do {
            try await auth.sendOtp(phone: "+919876543210", captchaToken: "t")
            XCTFail("expected an error")
        } catch let error as AuthError {
            XCTAssertEqual(error.message, "We couldn't send your code. Please try again.")
        } catch { XCTFail("unexpected \(error)") }
    }

    func testServerErrorWithoutMessageShowsFriendlyText() async {
        StubAuthServer.responses["AuthSendOtp"] = (502, "<html>bad gateway</html>")
        do {
            try await auth.sendOtp(phone: "+919876543210", captchaToken: "t")
            XCTFail("expected an error")
        } catch let error as AuthError {
            XCTAssertEqual(error.code, .network)
            XCTAssertEqual(error.message, "We couldn't send your code. Check your connection and try again.")
        } catch { XCTFail("unexpected \(error)") }
    }

    func testVerifyOtpReturnsSession() async throws {
        let exp = Date().addingTimeInterval(900).timeIntervalSince1970.rounded()
        let token = makeJWT(exp: exp)
        StubAuthServer.responses["AuthVerifyOtp"] = (200, """
            {"data":{"authVerifyOtp":{"status":"success","auth_token":"\(token)","refresh_token":"rt1","id":"user-1"}}}
            """)
        let session = try await auth.verifyOtp(phone: "+919876543210", otp: "123456")
        XCTAssertEqual(session.authToken, token)
        XCTAssertEqual(session.refreshToken, "rt1")
        XCTAssertEqual(session.userId, "user-1")
        XCTAssertEqual(session.phone, "+919876543210")
        XCTAssertEqual(session.tokenExpiry.timeIntervalSince1970, exp, accuracy: 1)
        XCTAssertEqual(StubAuthServer.calls.first?.variables["otp"] as? String, "123456")
        XCTAssertEqual(StubAuthServer.calls.first?.headers["X-Source-App"], "AgentPanda")
    }

    func testWrongCode() async {
        StubAuthServer.responses["AuthVerifyOtp"] = (200, #"{"data":{"authVerifyOtp":{"status":"failed","auth_token":"","id":""}}}"#)
        do {
            _ = try await auth.verifyOtp(phone: "+919876543210", otp: "000000")
            XCTFail("expected an error")
        } catch let error as AuthError {
            XCTAssertEqual(error.code, .invalidCode)
            XCTAssertEqual(error.message, "That code doesn't match. Check the 6 digits and try again.")
        } catch { XCTFail("unexpected \(error)") }
    }

    func testRefreshReturnsNewTokens() async throws {
        StubAuthServer.responses["AuthRefreshToken"] = (200, #"{"data":{"authRefreshToken":{"status":"success","auth_token":"opaque-2","refresh_token":"rt2","id":"user-1"}}}"#)
        let before = Date()
        let next = try await auth.refresh(userId: "user-1", refreshToken: "rt1")
        XCTAssertEqual(next.authToken, "opaque-2")
        XCTAssertEqual(next.refreshToken, "rt2")
        // An opaque token: the default 15-minute lifetime.
        XCTAssertEqual(next.tokenExpiry.timeIntervalSince(before), 15 * 60, accuracy: 5)
        let call = try XCTUnwrap(StubAuthServer.calls.first)
        XCTAssertEqual(call.variables["user_id"] as? String, "user-1")
        XCTAssertEqual(call.variables["refresh_token"] as? String, "rt1")
    }

    func testRefreshOfAnEndedSession() async {
        StubAuthServer.responses["AuthRefreshToken"] = (200, #"{"errors":[{"message":"Invalid refresh token"}]}"#)
        do {
            _ = try await auth.refresh(userId: "user-1", refreshToken: "old")
            XCTFail("expected an error")
        } catch is RefreshTokenInvalidError {
        } catch { XCTFail("unexpected \(error)") }

        StubAuthServer.responses["AuthRefreshToken"] = (200, #"{"data":{"authRefreshToken":null}}"#)
        do {
            _ = try await auth.refresh(userId: "user-1", refreshToken: "old")
            XCTFail("expected an error")
        } catch is RefreshTokenInvalidError {
        } catch { XCTFail("unexpected \(error)") }
    }

    func testRefreshWhileTheServerIsDownIsNotASignOut() async {
        StubAuthServer.responses["AuthRefreshToken"] = (503, "{}")
        do {
            _ = try await auth.refresh(userId: "user-1", refreshToken: "rt1")
            XCTFail("expected an error")
        } catch is RefreshTokenInvalidError {
            XCTFail("a server outage must not end the session")
        } catch {}
    }

    func testFullNameSkipsPlaceholders() async {
        StubAuthServer.responses["GetUserDetails"] = (200, #"{"data":{"wGetInfoV3":{"fullname":"Priya Sharma"}}}"#)
        let name = await auth.fetchFullName(token: "t")
        XCTAssertEqual(name, "Priya Sharma")
        XCTAssertEqual(StubAuthServer.calls.first?.headers["Authorization"], "Bearer t")

        StubAuthServer.responses["GetUserDetails"] = (200, #"{"data":{"wGetInfoV3":{"fullname":"New User"}}}"#)
        let placeholder = await auth.fetchFullName(token: "t")
        XCTAssertNil(placeholder)
    }

    func testTokenHelpers() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(SubspaceAuthService.estimatedExpiry(makeJWT(exp: 1_000_900), now: now).timeIntervalSince1970, 1_000_900)
        XCTAssertEqual(SubspaceAuthService.estimatedExpiry("not-a-jwt", now: now), now.addingTimeInterval(900))
        XCTAssertEqual(SubspaceAuthService.errorCode("OTP expired"), .expired)
        XCTAssertEqual(SubspaceAuthService.errorCode("Incorrect OTP"), .invalidCode)
        XCTAssertEqual(SubspaceAuthService.errorCode("Something else"), .network)
        XCTAssertTrue(SubspaceAuthService.isRefreshInvalid("Refresh token revoked"))
        XCTAssertFalse(SubspaceAuthService.isRefreshInvalid("timeout"))
        XCTAssertTrue(SubspaceAuthService.isPlaceholderName("  user "))
        XCTAssertFalse(SubspaceAuthService.isPlaceholderName("Asha"))
    }
}

// MARK: - Account session

/// KeychainService without touching the real defaults.
final class InMemoryKeychain: KeychainService {
    var values: [String: String] = [:]
    override func store(key: String, value: String) { values[key] = value }
    override func retrieve(key: String) -> String? { values[key] }
    override func delete(key: String) { values[key] = nil }
}

@MainActor
final class AccountManagerTests: XCTestCase {
    private var storage: InMemoryKeychain!
    private var auth: SubspaceAuthService!

    override func setUp() async throws {
        StubAuthServer.reset()
        storage = InMemoryKeychain()
        auth = SubspaceAuthService(endpoint: URL(string: "https://auth.test/v1/graphql")!,
                                   session: StubAuthServer.session())
    }

    private func session(expiresIn seconds: TimeInterval, token: String = "tok-1") -> AuthSession {
        AuthSession(authToken: token, refreshToken: "rt-1", userId: "user-1", phone: "+919876543210",
                    tokenExpiry: Date().addingTimeInterval(seconds))
    }

    func testSignInIsStoredAndSignOutClearsIt() async throws {
        let account = AccountManager(auth: auth, storage: storage)
        XCTAssertFalse(account.isSignedIn)

        account.completeSignIn(session(expiresIn: 900))
        XCTAssertTrue(account.isSignedIn)
        XCTAssertEqual(AccountManager.load(from: storage)?.userId, "user-1")

        account.signOut()
        XCTAssertFalse(account.isSignedIn)
        XCTAssertNil(storage.values[AccountManager.storageKey])
    }

    func testAFreshTokenIsNotRenewed() async {
        let account = AccountManager(auth: auth, storage: storage)
        account.completeSignIn(session(expiresIn: 900))
        let token = await account.freshToken()
        XCTAssertEqual(token, "tok-1")
        XCTAssertFalse(StubAuthServer.calls.contains { $0.operation == "AuthRefreshToken" })
    }

    func testAnExpiringTokenIsRenewedAndStored() async {
        StubAuthServer.responses["AuthRefreshToken"] = (200, #"{"data":{"authRefreshToken":{"auth_token":"tok-2","refresh_token":"rt-2"}}}"#)
        let account = AccountManager(auth: auth, storage: storage)
        account.completeSignIn(session(expiresIn: 30))
        let token = await account.freshToken()
        XCTAssertEqual(token, "tok-2")
        XCTAssertEqual(account.session?.refreshToken, "rt-2")
        XCTAssertEqual(AccountManager.load(from: storage)?.authToken, "tok-2")
    }

    func testAnEndedSessionSignsOut() async {
        StubAuthServer.responses["AuthRefreshToken"] = (200, #"{"errors":[{"message":"Refresh token expired"}]}"#)
        let account = AccountManager(auth: auth, storage: storage)
        account.completeSignIn(session(expiresIn: -10))
        let token = await account.freshToken()
        XCTAssertNil(token)
        XCTAssertFalse(account.isSignedIn)
        XCTAssertEqual(account.signedOutReason, "Your session ended. Please sign in again.")
        XCTAssertNil(storage.values[AccountManager.storageKey])
    }

    func testOfflineRefreshKeepsTheSession() async {
        StubAuthServer.responses["AuthRefreshToken"] = (503, "{}")
        let account = AccountManager(auth: auth, storage: storage)
        account.completeSignIn(session(expiresIn: -10))
        _ = await account.freshToken()
        XCTAssertTrue(account.isSignedIn)
        XCTAssertNil(account.signedOutReason)
    }

    func testStoredSessionIsRestoredAtLaunch() async {
        let first = AccountManager(auth: auth, storage: storage)
        first.completeSignIn(session(expiresIn: 900))
        let relaunched = AccountManager(auth: auth, storage: storage)
        XCTAssertEqual(relaunched.session?.userId, "user-1")
        XCTAssertEqual(relaunched.session?.phone, "+919876543210")
    }
}
