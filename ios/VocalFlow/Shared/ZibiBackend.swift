import Foundation

/// Where Zibi's speech-to-text and AI run: the superduperfast server, which holds the Deepgram and
/// OpenRouter keys. The app signs its requests with the user's Subspace login token, so users never
/// enter API keys.
///
/// - `GET  /zibi/listen`  WebSocket, passed through to Deepgram live transcription (same query params)
/// - `POST /zibi/polish`  OpenAI-style chat completions, answered by OpenRouter (the server picks the model)
/// - `GET  /zibi/models`  Deepgram's model list
///
/// The server address is `ZibiBackendURL` in Info.plist.
final class ZibiBackend: @unchecked Sendable {
    static let shared = ZibiBackend()

    /// Posted (main queue) when something needs the account while signed out, e.g. the dictation
    /// hotkey — the app brings its window forward on the sign-in page. (Unused on iOS: the
    /// keyboard gets "Open Zibi and sign in" through the shared dictation state instead.)
    static let signInNeeded = Notification.Name("ZibiSignInNeeded")
    /// Posted when the server says today's streaming time is used up (the Mac's usage meter fills).
    static let dailyLimitReached = Notification.Name("ZibiDailyLimitReached")

    /// Whether the server refused because a daily cap is used up (streaming time or AI calls):
    /// 429 with `Retry-After` (seconds to midnight, India time). A 429 without it is a moment's
    /// rate limit, worth retrying; this one isn't until tomorrow.
    static func isDailyLimit(_ response: URLResponse?) -> Bool {
        guard let http = response as? HTTPURLResponse, http.statusCode == 429 else { return false }
        return http.value(forHTTPHeaderField: "Retry-After") != nil
    }

    let baseURL: URL

    private let lock = NSLock()
    private var tokenSource: (@Sendable () async -> String?)?
    private var signedIn = false

    init(baseURL: URL = ZibiBackend.configuredBaseURL) {
        self.baseURL = baseURL
    }

    /// `ZibiBackendURL` from Info.plist; production when it's missing.
    /// (iOS copy: the Mac falls back to localhost, which an iPhone can't reach.)
    static var configuredBaseURL: URL {
        if let raw = Bundle.main.object(forInfoDictionaryKey: "ZibiBackendURL") as? String,
           let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)), url.host != nil {
            return url
        }
        return URL(string: "https://superapi.subspace.money")!
    }

    // MARK: - Session

    /// Set at launch: returns the signed-in user's login token (renewed if it's about to expire).
    func configure(token: @escaping @Sendable () async -> String?) {
        lock.lock(); defer { lock.unlock() }
        tokenSource = token
    }

    /// Kept in step with the account, for code that must decide synchronously (the hotkey).
    func setSignedIn(_ value: Bool) {
        lock.lock(); defer { lock.unlock() }
        signedIn = value
    }

    var isSignedIn: Bool {
        lock.lock(); defer { lock.unlock() }
        return signedIn
    }

    /// The login token to send, or nil when signed out.
    func token() async -> String? {
        let source = lock.withLock { tokenSource }
        return await source?()
    }

    // MARK: - Routes

    var listenURL: URL {
        var components = URLComponents(url: url("zibi/listen"), resolvingAgainstBaseURL: false)!
        components.scheme = components.scheme == "https" ? "wss" : "ws"
        return components.url!
    }

    var polishURL: URL { url("zibi/polish") }
    var modelsURL: URL { url("zibi/models") }

    private func url(_ path: String) -> URL {
        baseURL.appendingPathComponent(path)
    }
}
