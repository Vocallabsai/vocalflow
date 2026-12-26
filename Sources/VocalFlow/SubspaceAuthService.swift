import Foundation

// Phone sign-in through Subspace's auth service (goFlash), the same calls JetMail's and
// EazyReach's sign-in make (JetMail: lib/auth/goflash.ts):
// authSendOtp (with a Cap captcha token) → authVerifyOtp → a login token plus a refresh token,
// then authRefreshToken before the login token expires and logout(refresh_token) to end the session.
// Platform-agnostic (URLSession only), like DeepgramService and LLMService.

/// A signed-in account.
struct AuthSession: Codable, Equatable {
    var authToken: String
    /// Renews `authToken`. Each refresh token works once: refreshing returns a new one.
    var refreshToken: String?
    var userId: String
    /// "+919876543210"
    var phone: String
    /// When the login token expires.
    var tokenExpiry: Date
    /// The account's name on Subspace, when it has a real one.
    var name: String?
}

enum AuthErrorCode: Equatable {
    case expired, rateLimited, invalidCode, network
}

/// A sign-in step that failed, with a message to show as it is.
struct AuthError: LocalizedError, Equatable {
    let code: AuthErrorCode
    let message: String
    var errorDescription: String? { message }
}

/// The session is over (refresh token invalid, expired or revoked): the user has to sign in again.
struct RefreshTokenInvalidError: Error {}

/// A GraphQL error message, or a failed request.
struct GraphQLRequestError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

final class SubspaceAuthService {
    /// The Subspace Hasura that JetMail and EazyReach sign in through.
    static let defaultEndpoint = URL(string: "https://db.subspace.money/v1/graphql")!
    /// Which app is signing in (JetMail sends "Jetmail", EazyReach "Eazyreach").
    static let sourceApp = "AgentPanda"
    /// Assumed when the token's expiry can't be read (EazyReach and JetMail do the same).
    static let defaultTokenLifetime: TimeInterval = 15 * 60

    private let endpoint: URL
    private let session: URLSession

    init(endpoint: URL = SubspaceAuthService.defaultEndpoint, session: URLSession = .shared) {
        self.endpoint = endpoint
        self.session = session
    }

    // MARK: - Sign-in

    /// Sends the 6-digit code to `phone` ("+<country code><number>").
    func sendOtp(phone: String, captchaToken: String) async throws {
        let data: [String: Any]
        do {
            data = try await gql("""
                mutation AuthSendOtp($phone: String!, $recaptcha_token: String!) {
                  authSendOtp(credentials: { phone: $phone, recaptcha_token: $recaptcha_token }) { status request_id }
                }
                """, ["phone": phone, "recaptcha_token": captchaToken], sourceApp: true)
        } catch {
            throw Self.authError(error, fallback: "We couldn't send your code. Check your connection and try again.")
        }
        let status = (data["authSendOtp"] as? [String: Any])?["status"] as? String
        guard status == "success" else {
            throw AuthError(code: .network, message: "We couldn't send your code. Please try again.")
        }
    }

    /// Checks the code; a signed-in session when it matches.
    func verifyOtp(phone: String, otp: String) async throws -> AuthSession {
        let data: [String: Any]
        do {
            data = try await gql("""
                mutation AuthVerifyOtp($phone: String!, $otp: String!) {
                  authVerifyOtp(request: { phone: $phone, otp: $otp }) { status auth_token refresh_token id deviceInfoSaved }
                }
                """, ["phone": phone, "otp": otp], sourceApp: true)
        } catch {
            throw Self.authError(error, fallback: "Verification failed. Please try again.")
        }
        let r = data["authVerifyOtp"] as? [String: Any]
        let status = r?["status"] as? String ?? "success"
        guard status == "success",
              let token = r?["auth_token"] as? String, !token.isEmpty,
              let id = r?["id"] as? String, !id.isEmpty else {
            throw AuthError(code: .invalidCode, message: "That code doesn't match. Check the 6 digits and try again.")
        }
        return AuthSession(authToken: token, refreshToken: r?["refresh_token"] as? String,
                           userId: id, phone: phone, tokenExpiry: Self.estimatedExpiry(token))
    }

    // MARK: - Session

    /// A new login token and a new refresh token (the old one stops working).
    /// Throws `RefreshTokenInvalidError` when the session is over.
    func refresh(userId: String, refreshToken: String) async throws
        -> (authToken: String, refreshToken: String?, tokenExpiry: Date) {
        let data: [String: Any]
        do {
            data = try await gql("""
                mutation AuthRefreshToken($refresh_token: String!, $user_id: uuid!) {
                  authRefreshToken(refresh_token: $refresh_token, user_id: $user_id) { status auth_token refresh_token id }
                }
                """, ["user_id": userId, "refresh_token": refreshToken])
        } catch let error as GraphQLRequestError {
            if Self.isRefreshInvalid(error.message) { throw RefreshTokenInvalidError() }
            throw error
        }
        guard let r = data["authRefreshToken"] as? [String: Any] else { throw RefreshTokenInvalidError() }
        guard let token = r["auth_token"] as? String, !token.isEmpty else {
            throw GraphQLRequestError(message: "Invalid refresh token response")
        }
        return (token, r["refresh_token"] as? String, Self.estimatedExpiry(token))
    }

    /// When a login token expires, from the auth service; nil when it can't say.
    func lookupTokenExpiry(_ token: String) async -> Date? {
        guard let data = try? await gql("""
            query AuthIntrospectToken($token: String!) { authIntrospectToken(token: $token) { valid id exp } }
            """, ["token": token], token: token),
              let exp = (data["authIntrospectToken"] as? [String: Any])?["exp"] as? Double, exp > 0 else { return nil }
        return Date(timeIntervalSince1970: exp)
    }

    /// Ends the session at the auth service (best effort, at most 5 seconds).
    func revoke(refreshToken: String) async {
        _ = try? await gql("""
            mutation Logout($refreshToken: String!) { logout(request: { refresh_token: $refreshToken }) { success message } }
            """, ["refreshToken": refreshToken], timeout: 5)
    }

    /// The account's Subspace name (nil when it has none yet, or it can't be read).
    func fetchFullName(token: String) async -> String? {
        guard let data = try? await gql("""
            query GetUserDetails($lang: String = "", $version: Int = 10) {
              wGetInfoV3(request: { lang: $lang, version: $version }) { fullname }
            }
            """, ["lang": "en", "version": 10], token: token),
              let name = (data["wGetInfoV3"] as? [String: Any])?["fullname"] as? String,
              !Self.isPlaceholderName(name) else { return nil }
        return name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Helpers (internal for tests)

    /// When a login token expires, as far as can be told at once: its own `exp` claim when
    /// readable, else the default lifetime. `lookupTokenExpiry` corrects it in the background.
    static func estimatedExpiry(_ token: String, now: Date = Date()) -> Date {
        if let exp = jwtClaims(token)?["exp"] as? Double, exp > 0 {
            return Date(timeIntervalSince1970: exp)
        }
        return now.addingTimeInterval(defaultTokenLifetime)
    }

    /// The readable claims of a JWT, or nil (EazyReach-style tokens keep their claims encrypted).
    static func jwtClaims(_ token: String) -> [String: Any]? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        var b64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        b64 += String(repeating: "=", count: (4 - b64.count % 4) % 4)
        guard let data = Data(base64Encoded: b64) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func errorCode(_ message: String) -> AuthErrorCode {
        let m = message.lowercased()
        if m.contains("expired") { return .expired }
        if m.contains("too many") || m.contains("rate") || m.contains("limit") { return .rateLimited }
        if m.contains("invalid") || m.contains("incorrect") || m.contains("match") { return .invalidCode }
        return .network
    }

    static func isRefreshInvalid(_ message: String) -> Bool {
        let m = message.lowercased()
        return ["invalid refresh token", "refresh token not found", "refresh token expired",
                "refresh token revoked", "session expired"].contains { m.contains($0) }
    }

    /// Names an account gets before anyone types one.
    static func isPlaceholderName(_ name: String?) -> Bool {
        let n = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return n.isEmpty || ["user", "new user", "jetmail user", "eazyreach user", "zibi user", "agentpanda user"].contains(n)
    }

    /// The server's message when it gave one, else `fallback` (no raw networking errors on screen).
    private static func authError(_ error: Error, fallback: String) -> AuthError {
        if let gqlError = error as? GraphQLRequestError, !gqlError.message.hasPrefix("Request failed") {
            return AuthError(code: errorCode(gqlError.message), message: gqlError.message)
        }
        return AuthError(code: .network, message: fallback)
    }

    private func gql(_ query: String, _ variables: [String: Any], token: String? = nil,
                     sourceApp: Bool = false, timeout: TimeInterval = 20) async throws -> [String: Any] {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if sourceApp { request.setValue(Self.sourceApp, forHTTPHeaderField: "X-Source-App") }
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])

        let (body, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        if let message = (json?["errors"] as? [[String: Any]])?.first?["message"] as? String, !message.isEmpty {
            throw GraphQLRequestError(message: message)
        }
        guard (200..<300).contains(status), let data = json?["data"] as? [String: Any] else {
            throw GraphQLRequestError(message: "Request failed (\(status))")
        }
        return data
    }
}
