import SwiftUI
import UIKit
import WebKit

// iOS copy of Sources/VocalFlow/CapCaptcha.swift: same widget version, SRI hash, captcha endpoint
// and page origin. Only the host view differs (UIViewRepresentable instead of NSViewRepresentable).

/// The invisible Cap captcha that Subspace's `authSendOtp` requires (`recaptcha_token`), run the
/// way JetMail's sign-in runs it (lib/auth/cap.ts): the official widget — this exact version,
/// checked against its hash — loads with the sign-in form, one challenge is solved in the
/// background while the number is typed, and each token is used once with the next one solved
/// right after. It runs in real WebKit rather than a re-implementation, so it keeps working
/// whatever the captcha server asks of a browser.
///
/// The web view has to sit in a window (see `CapCaptchaHost`) or WebKit throttles it.
@MainActor
final class CapCaptcha: NSObject {
    static let apiEndpoint = "https://cap.subspace.money/0a4042c7c7/"
    /// A new widget version needs a new hash:
    /// `openssl dgst -sha384 -binary cap.min.js | openssl base64 -A`
    static let widgetSrc = "https://cdn.jsdelivr.net/npm/@cap.js/widget@0.1.58/cap.min.js"
    static let widgetSRI = "sha384-KhjwzP/vdfVipXU8YRs7tdYICX7Bcpl4biGuQZgNkwICZe/3Xm7KKezqHn/1SZWX"
    private static let solveTimeout: TimeInterval = 30
    private static let loadTimeout: TimeInterval = 20

    struct Failure: LocalizedError {
        var errorDescription: String? { "Security verification failed. Please try again." }
    }

    let webView: WKWebView

    private enum PageState { case loading, ready, failed }
    private var pageState: PageState = .loading
    private var pageWaiters: [CheckedContinuation<Void, Error>] = []
    private var loadGeneration = 0

    private var solveContinuation: CheckedContinuation<String, Error>?
    private var solveGeneration = 0
    /// A solve started ahead of time (or in progress), shared by whoever asks next.
    private var pending: (id: Int, startedAt: Date, task: Task<String, Error>)?
    private var nextPendingID = 0
    private static let maxTokenAge: TimeInterval = 4 * 60

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        super.init()
        webView.configuration.userContentController.add(CapScriptHandler(self), name: "cap")
        loadPage()
    }

    /// Starts solving in the background, so a token is ready when the user presses Continue.
    func prepare() {
        if pending == nil { _ = startSolve() }
    }

    /// A fresh captcha token for one `authSendOtp` call.
    func token() async throws -> String {
        // A token solved long ago (the form sat open) may have expired at the captcha server.
        if let p = pending, Date().timeIntervalSince(p.startedAt) > Self.maxTokenAge {
            p.task.cancel()
            pending = nil
            evaluate("window.pandaReset()")
        }
        let task = pending?.task ?? startSolve()
        do {
            let token = try await task.value
            pending = nil
            evaluate("window.pandaReset()")
            // Solve the next one (a resend needs a new token), like JetMail does.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.prepare() }
            guard !token.isEmpty else { throw Failure() }
            return token
        } catch {
            NSLog("[auth] captcha failed: %@", String(describing: error))
            throw Failure()
        }
    }

    // MARK: - Solving

    private func startSolve() -> Task<String, Error> {
        nextPendingID += 1
        let id = nextPendingID
        let task = Task { @MainActor [weak self] () throws -> String in
            guard let self else { throw Failure() }
            do {
                return try await self.solveOnce()
            } catch {
                // Let the next attempt start over (e.g. it was offline when the form opened).
                if self.pending?.id == id { self.pending = nil }
                throw error
            }
        }
        pending = (id, Date(), task)
        return task
    }

    private func solveOnce() async throws -> String {
        try await pageLoaded()
        return try await withCheckedThrowingContinuation { continuation in
            solveContinuation?.resume(throwing: Failure())
            solveContinuation = continuation
            solveGeneration += 1
            let generation = solveGeneration
            evaluate("window.pandaSolve()")
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.solveTimeout) { [weak self] in
                guard let self, self.solveGeneration == generation else { return }
                self.finishSolve(.failure(Failure()))
            }
        }
    }

    private func finishSolve(_ result: Result<String, Error>) {
        guard let continuation = solveContinuation else { return }
        solveContinuation = nil
        solveGeneration += 1
        continuation.resume(with: result)
    }

    // MARK: - Page

    private func loadPage() {
        pageState = .loading
        loadGeneration += 1
        let generation = loadGeneration
        // An https base makes the page a secure context (WebCrypto, workers); the captcha
        // server accepts any origin. Nothing is ever requested from this address.
        webView.loadHTMLString(Self.html, baseURL: URL(string: "https://app.agentpanda.invalid/"))
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.loadTimeout) { [weak self] in
            guard let self, self.loadGeneration == generation, self.pageState == .loading else { return }
            self.pageDidLoad(ok: false)
        }
    }

    private func pageLoaded() async throws {
        switch pageState {
        case .ready: return
        case .failed: loadPage() // the widget didn't load last time: try again
        case .loading: break
        }
        try await withCheckedThrowingContinuation { pageWaiters.append($0) }
    }

    private func pageDidLoad(ok: Bool) {
        pageState = ok ? .ready : .failed
        let waiters = pageWaiters
        pageWaiters = []
        for waiter in waiters {
            if ok { waiter.resume() } else { waiter.resume(throwing: Failure()) }
        }
    }

    fileprivate func handle(_ body: Any) {
        guard let message = body as? [String: Any], let type = message["type"] as? String else { return }
        switch type {
        case "ready":
            pageDidLoad(ok: true)
        case "loadError":
            pageDidLoad(ok: false)
        case "token":
            finishSolve(.success(message["token"] as? String ?? ""))
        case "error":
            NSLog("[auth] captcha error: %@", message["message"] as? String ?? "unknown")
            finishSolve(.failure(Failure()))
        default:
            break
        }
    }

    private func evaluate(_ script: String) {
        // Trailing `true` so WebKit always gets a result it can return.
        webView.evaluateJavaScript(script + "; true") { [weak self] _, error in
            guard let error else { return }
            Task { @MainActor in
                NSLog("[auth] captcha script failed: %@", error.localizedDescription)
                self?.finishSolve(.failure(Failure()))
            }
        }
    }

    private static let html = """
        <!doctype html>
        <html><head><meta charset="utf-8">
        <script>
          function pandaPost(m) { try { window.webkit.messageHandlers.cap.postMessage(m); } catch (e) {} }
          let pandaCap = null;
          window.pandaSolve = function () {
            try {
              if (!window.Cap) { pandaPost({ type: "error", message: "Cap widget did not load" }); return; }
              if (!pandaCap) pandaCap = new window.Cap({ apiEndpoint: "\(apiEndpoint)" });
              const w = pandaCap.widget;
              const done = () => { w.removeEventListener("solve", onSolve); w.removeEventListener("error", onError); };
              const onSolve = (e) => { done(); pandaPost({ type: "token", token: (e.detail && e.detail.token) || pandaCap.token || "" }); };
              const onError = () => { done(); pandaPost({ type: "error", message: "Cap solve error" }); };
              w.addEventListener("solve", onSolve);
              w.addEventListener("error", onError);
              Promise.resolve(pandaCap.solve()).catch((e) => { done(); pandaPost({ type: "error", message: String((e && e.message) || e) }); });
            } catch (e) {
              pandaPost({ type: "error", message: String((e && e.message) || e) });
            }
          };
          window.pandaReset = function () { try { if (pandaCap) pandaCap.reset(); } catch (e) {} };
        </script>
        <script src="\(widgetSrc)" integrity="\(widgetSRI)" crossorigin="anonymous"
                onload="pandaPost({ type: 'ready' })" onerror="pandaPost({ type: 'loadError' })"></script>
        </head><body></body></html>
        """
}

/// Forwards widget messages without the content controller keeping `CapCaptcha` alive.
private final class CapScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: CapCaptcha?
    init(_ target: CapCaptcha) { self.target = target }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        let body = message.body
        Task { @MainActor [weak target] in target?.handle(body) }
    }
}

/// Puts the captcha's web view in the window — 1×1, nearly transparent but not hidden — so
/// WebKit runs it at full speed (a hidden or detached web view gets throttled).
struct CapCaptchaHost: UIViewRepresentable {
    let captcha: CapCaptcha

    func makeUIView(context: Context) -> WKWebView { captcha.webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
