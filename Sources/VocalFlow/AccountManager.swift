import AppKit
import Foundation

/// The signed-in AgentPanda account (Subspace phone sign-in, the same accounts as JetMail and EazyReach).
///
/// Signing in is optional: dictation and notes work without it. The session is stored the way
/// the app stores the account session with `KeychainService`. The login token lives ~15 minutes; it is renewed
/// when something asks for it (`freshToken()`), at launch, and after the Mac wakes — not on a
/// timer, so an idle menu-bar app doesn't call the auth service all day.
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
    /// Renew the login token this long before it expires.
    private static let refreshMargin: TimeInterval = 60

    private var refreshing: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?

    init(auth: SubspaceAuthService = SubspaceAuthService(), storage: KeychainService = KeychainService()) {
        self.auth = auth
        self.storage = storage
        self.session = Self.load(from: storage)

        if session != nil {
            Task { [weak self] in
                await self?.ensureFreshToken()
                await self?.loadName()
            }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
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
