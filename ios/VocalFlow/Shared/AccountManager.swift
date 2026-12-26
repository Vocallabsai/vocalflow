import Combine
import Foundation
import UIKit

// iOS copy of Sources/VocalFlow/AccountManager.swift. Changes from the Mac:
// - renews on UIApplication.willEnterForegroundNotification instead of NSWorkspace wake
//   (and imports Combine, which AppKit brought in on the Mac);
// - the session lives in the real Keychain (see KeychainService.swift), and a fresh install
//   clears it (Keychain items outlive an uninstall on iOS);
// - no Profile page, so `onNameLoaded` is unused; the name is shown from `session.name`.

/// The signed-in AgentPanda account (Subspace phone sign-in, the same accounts as JetMail and EazyReach).
///
/// Dictation, AI Polish and meetings go through AgentPanda's server, which needs the login token.
/// The login token lives ~15 minutes; it is renewed when something asks for it (`freshToken()`),
/// at launch, and when the app comes to the foreground — not on a timer.
@MainActor
final class AccountManager: ObservableObject {
    @Published private(set) var session: AuthSession?
    /// Why the account was signed out without the user asking (shown on the sign-in form).
    @Published var signedOutReason: String?

    /// Called with the account's Subspace name once it is known.
    var onNameLoaded: ((String) -> Void)?

    var isSignedIn: Bool { session != nil }

    let auth: SubspaceAuthService
    private let storage: KeychainService
    static let storageKey = "subspace_session"
    /// Set in the app's own defaults (deleted with the app); missing = fresh install.
    private static let installedKey = "zibi_installed"
    /// Renew the login token this long before it expires.
    private static let refreshMargin: TimeInterval = 60

    private var refreshing: Task<Void, Never>?
    private var foregroundObserver: NSObjectProtocol?

    init(auth: SubspaceAuthService = SubspaceAuthService(), storage: KeychainService = KeychainService()) {
        self.auth = auth
        self.storage = storage
        if !UserDefaults.standard.bool(forKey: Self.installedKey) {
            // A session left in the Keychain by an earlier install: don't sign in with it.
            storage.delete(key: Self.storageKey)
            UserDefaults.standard.set(true, forKey: Self.installedKey)
        }
        self.session = Self.load(from: storage)

        if session != nil {
            Task { [weak self] in
                await self?.ensureFreshToken()
                await self?.loadName()
            }
        }
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.ensureFreshToken() }
        }
    }

    // MARK: - Sign in / out

    /// Signs in with a verified session; the name and the exact token expiry load in the background.
    func completeSignIn(_ newSession: AuthSession) {
        signedOutReason = nil
        setSession(newSession)
        Task { [weak self] in
            await self?.correctExpiry(newSession.authToken)
            await self?.loadName()
        }
    }

    /// Ends the session here and at the auth service (the refresh token is revoked).
    func signOut() {
        if let refreshToken = session?.refreshToken {
            let auth = self.auth
            Task { await auth.revoke(refreshToken: refreshToken) }
        }
        refreshing?.cancel()
        refreshing = nil
        setSession(nil)
    }

    // MARK: - Token

    /// The login token, renewed first when it is about to expire; nil when signed out.
    func freshToken() async -> String? {
        await ensureFreshToken()
        return session?.authToken
    }

    /// Renews the login token when it expires within a minute (or now, with `force`).
    func ensureFreshToken(force: Bool = false) async {
        guard let current = session, let refreshToken = current.refreshToken else { return }
        if !force && current.tokenExpiry.timeIntervalSinceNow > Self.refreshMargin { return }
        // One renewal at a time: a refresh token works once, so two together would end the session.
        if let refreshing {
            await refreshing.value
            return
        }
        let task = Task { [weak self] () -> Void in await self?.refresh(current, refreshToken) }
        refreshing = task
        await task.value
        refreshing = nil
    }

    private func refresh(_ current: AuthSession, _ refreshToken: String) async {
        do {
            let next = try await auth.refresh(userId: current.userId, refreshToken: refreshToken)
            guard var s = session, s.authToken == current.authToken else { return } // signed out or replaced meanwhile
            s.authToken = next.authToken
            s.refreshToken = next.refreshToken ?? refreshToken
            s.tokenExpiry = next.tokenExpiry
            setSession(s)
            await correctExpiry(next.authToken)
        } catch is RefreshTokenInvalidError {
            guard session?.authToken == current.authToken else { return }
            NSLog("[auth] session ended, signing out")
            signedOutReason = "Your session ended. Please sign in again."
            setSession(nil)
        } catch {
            // Offline or the auth service is down: keep the session and try again next time.
            NSLog("[auth] token refresh failed, will retry: %@", error.localizedDescription)
        }
    }

    /// Replaces the estimated expiry with the auth service's.
    private func correctExpiry(_ token: String) async {
        guard let exp = await auth.lookupTokenExpiry(token),
              var s = session, s.authToken == token, s.tokenExpiry != exp else { return }
        s.tokenExpiry = exp
        setSession(s)
    }

    /// The account's Subspace name (wGetInfoV3), kept in the session.
    private func loadName() async {
        guard let token = await freshToken(),
              let name = await auth.fetchFullName(token: token),
              var s = session, s.authToken == token else { return }
        if s.name != name {
            s.name = name
            setSession(s)
        }
        onNameLoaded?(name)
    }

    // MARK: - Storage

    private func setSession(_ newSession: AuthSession?) {
        session = newSession
        if let newSession, let data = try? JSONEncoder().encode(newSession),
           let json = String(data: data, encoding: .utf8) {
            storage.store(key: Self.storageKey, value: json)
        } else {
            storage.delete(key: Self.storageKey)
        }
    }

    static func load(from storage: KeychainService) -> AuthSession? {
        guard let json = storage.retrieve(key: storageKey), let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(AuthSession.self, from: data)
    }
}
