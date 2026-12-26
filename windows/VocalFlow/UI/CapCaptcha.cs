using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Windows;
using System.Windows.Threading;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.Wpf;

namespace VocalFlow.UI;

/// <summary>
/// The invisible Cap captcha that Subspace's <c>authSendOtp</c> requires (<c>recaptcha_token</c>), run
/// the way JetMail's sign-in and the macOS CapCaptcha run it: the official widget (this exact version,
/// checked against its hash) loads with the sign-in form, one challenge is solved in the background
/// while the number is typed, and each token is used once with the next one solved right after.
///
/// It runs in WebView2 (Edge). The page is served by the app at <c>https://app.agentpanda.invalid/</c> (the
/// Mac's base URL) through WebResourceRequested, so it is a secure context with a real origin, not
/// NavigateToString's opaque one. <see cref="View"/> must stay in the window, 1×1 and not Collapsed,
/// or Edge throttles it. UI thread only.
/// </summary>
public sealed class CapCaptcha
{
    public const string ApiEndpoint = "https://cap.subspace.money/0a4042c7c7/";
    /// <summary>A new widget version needs a new hash: <c>openssl dgst -sha384 -binary cap.min.js | openssl base64 -A</c></summary>
    public const string WidgetSrc = "https://cdn.jsdelivr.net/npm/@cap.js/widget@0.1.58/cap.min.js";
    public const string WidgetSri = "sha384-KhjwzP/vdfVipXU8YRs7tdYICX7Bcpl4biGuQZgNkwICZe/3Xm7KKezqHn/1SZWX";
    private const string PageUrl = "https://app.agentpanda.invalid/";

    private static readonly TimeSpan SolveTimeout = TimeSpan.FromSeconds(30);
    private static readonly TimeSpan LoadTimeout = TimeSpan.FromSeconds(20);
    /// <summary>A token solved long ago (the form sat open) may have expired at the captcha server.</summary>
    private static readonly TimeSpan MaxTokenAge = TimeSpan.FromMinutes(4);

    public sealed class Failure : Exception
    {
        public Failure(string? message = null) : base(message ?? "Security verification failed. Please try again.") { }
    }

    /// <summary>Host this in the window (1×1). It shows nothing.</summary>
    public WebView2 View { get; }

    private enum PageState { Loading, Ready, Failed }

    private CoreWebView2? _core;
    private bool _initFailed;
    private bool _runtimeMissing;
    private PageState _pageState = PageState.Loading;
    private readonly List<TaskCompletionSource> _pageWaiters = new();
    private int _loadGeneration;

    private TaskCompletionSource<string>? _solveTcs;
    private int _solveGeneration;
    /// <summary>A solve started ahead of time (or in progress), shared by whoever asks next.</summary>
    private (int Id, DateTimeOffset StartedAt, Task<string> Task)? _pending;
    private int _nextPendingId;

    public CapCaptcha()
    {
        View = new WebView2
        {
            Width = 1,
            Height = 1,
            HorizontalAlignment = HorizontalAlignment.Left,
            VerticalAlignment = VerticalAlignment.Top,
            Focusable = false,
            // Matches the window, so the one pixel never shows.
            DefaultBackgroundColor = System.Drawing.Color.FromArgb(0x12, 0x10, 0x0B),
            CreationProperties = new CoreWebView2CreationProperties
            {
                UserDataFolder = Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "VocalFlow", "WebView2"),
                // Nothing the captcha stores outlives the sign-in (the Mac uses a non-persistent store).
                IsInPrivateModeEnabled = true,
            },
        };
        _ = InitializeAsync();
    }

    /// <summary>Starts solving in the background, so a token is ready when the user presses Continue.</summary>
    public void Prepare()
    {
        if (_pending == null) StartSolve();
    }

    /// <summary>A fresh captcha token for one <c>authSendOtp</c> call.</summary>
    public async Task<string> TokenAsync()
    {
        if (_pending is { } p && DateTimeOffset.UtcNow - p.StartedAt > MaxTokenAge)
        {
            _pending = null;
            Evaluate("window.pandaReset()");
        }
        var task = _pending?.Task ?? StartSolve();
        try
        {
            var token = await task;
            _pending = null;
            Evaluate("window.pandaReset()");
            // Solve the next one (a resend needs a new token), like JetMail does.
            After(TimeSpan.FromMilliseconds(100), Prepare);
            if (string.IsNullOrEmpty(token)) throw new Failure();
            return token;
        }
        catch (Exception e)
        {
            Debug.WriteLine($"[auth] captcha failed: {e.Message}");
            throw new Failure(_runtimeMissing
                ? "AgentPanda needs the Microsoft Edge WebView2 Runtime to sign in. Install it from microsoft.com/edge/webview2, then try again."
                : null);
        }
    }

    // MARK: - Solving

    private Task<string> StartSolve()
    {
        var id = ++_nextPendingId;
        var task = SolveAsync(id);
        _pending = (id, DateTimeOffset.UtcNow, task);
        return task;
    }

    private async Task<string> SolveAsync(int id)
    {
        await Task.Yield(); // _pending is set before anything below can clear it
        try
        {
            await PageLoadedAsync();
            var tcs = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
            _solveTcs?.TrySetException(new Failure());
            _solveTcs = tcs;
            var generation = ++_solveGeneration;
            Evaluate("window.pandaSolve()");
            After(SolveTimeout, () =>
            {
                if (_solveGeneration == generation) FinishSolve(null);
            });
            return await tcs.Task;
        }
        catch
        {
            // Let the next attempt start over (e.g. it was offline when the form opened).
            if (_pending?.Id == id) _pending = null;
            throw;
        }
    }

    /// <summary>A token, or null for a failure.</summary>
    private void FinishSolve(string? token)
    {
        var tcs = _solveTcs;
        if (tcs == null) return;
        _solveTcs = null;
        _solveGeneration++;
        if (token != null) tcs.TrySetResult(token);
        else tcs.TrySetException(new Failure());
    }

    // MARK: - Page

    private async Task InitializeAsync()
    {
        try
        {
            await View.EnsureCoreWebView2Async();
            var core = View.CoreWebView2;
            core.Settings.AreDevToolsEnabled = false;
            core.Settings.AreDefaultContextMenusEnabled = false;
            core.Settings.IsStatusBarEnabled = false;
            core.AddWebResourceRequestedFilter(PageUrl + "*", CoreWebView2WebResourceContext.All);
            core.WebResourceRequested += OnWebResourceRequested;
            core.WebMessageReceived += OnWebMessageReceived;
            _core = core;
            LoadPage();
        }
        catch (Exception e)
        {
            Debug.WriteLine($"[auth] WebView2 unavailable: {e.Message}");
            _initFailed = true;
            _runtimeMissing = e is WebView2RuntimeNotFoundException;
            PageDidLoad(ok: false);
        }
    }

    private void LoadPage()
    {
        _pageState = PageState.Loading;
        var generation = ++_loadGeneration;
        if (_core == null)
        {
            // Still starting (it loads the page when ready), or WebView2 is missing.
            if (_initFailed) PageDidLoad(ok: false);
            return;
        }
        _core.Navigate(PageUrl);
        After(LoadTimeout, () =>
        {
            if (_loadGeneration == generation && _pageState == PageState.Loading) PageDidLoad(ok: false);
        });
    }

    private Task PageLoadedAsync()
    {
        if (_pageState == PageState.Ready) return Task.CompletedTask;
        var waiter = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        _pageWaiters.Add(waiter);
        if (_pageState == PageState.Failed) LoadPage(); // the widget didn't load last time: try again
        return waiter.Task;
    }

    private void PageDidLoad(bool ok)
    {
        _pageState = ok ? PageState.Ready : PageState.Failed;
        var waiters = _pageWaiters.ToList();
        _pageWaiters.Clear();
        foreach (var waiter in waiters)
        {
            if (ok) waiter.TrySetResult();
            else waiter.TrySetException(new Failure());
        }
    }

    private void OnWebResourceRequested(object? sender, CoreWebView2WebResourceRequestedEventArgs e)
    {
        if (_core == null) return;
        var isPage = e.Request.Uri == PageUrl || e.Request.Uri.StartsWith(PageUrl + "?", StringComparison.Ordinal);
        var body = new MemoryStream(isPage ? Encoding.UTF8.GetBytes(Html) : Array.Empty<byte>());
        e.Response = isPage
            ? _core.Environment.CreateWebResourceResponse(body, 200, "OK", "Content-Type: text/html; charset=utf-8")
            : _core.Environment.CreateWebResourceResponse(body, 404, "Not Found", "Content-Type: text/plain");
    }

    private void OnWebMessageReceived(object? sender, CoreWebView2WebMessageReceivedEventArgs e)
    {
        string? type, token = null, message = null;
        try
        {
            using var doc = JsonDocument.Parse(e.WebMessageAsJson);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return;
            type = root.TryGetProperty("type", out var t) ? t.GetString() : null;
            if (root.TryGetProperty("token", out var tok) && tok.ValueKind == JsonValueKind.String) token = tok.GetString();
            if (root.TryGetProperty("message", out var msg) && msg.ValueKind == JsonValueKind.String) message = msg.GetString();
        }
        catch (JsonException)
        {
            return;
        }
        switch (type)
        {
            case "ready": PageDidLoad(ok: true); break;
            case "loadError": PageDidLoad(ok: false); break;
            case "token": FinishSolve(token ?? ""); break;
            case "error":
                Debug.WriteLine($"[auth] captcha error: {message ?? "unknown"}");
                FinishSolve(null);
                break;
        }
    }

    private async void Evaluate(string script)
    {
        if (_core == null) return;
        try
        {
            // Trailing `true` so the script always has a result to return.
            await _core.ExecuteScriptAsync(script + "; true");
        }
        catch (Exception e)
        {
            Debug.WriteLine($"[auth] captcha script failed: {e.Message}");
            FinishSolve(null);
        }
    }

    private void After(TimeSpan delay, Action action)
    {
        var timer = new DispatcherTimer(DispatcherPriority.Normal, View.Dispatcher) { Interval = delay };
        timer.Tick += (_, _) =>
        {
            timer.Stop();
            action();
        };
        timer.Start();
    }

    private static readonly string Html = $$"""
        <!doctype html>
        <html><head><meta charset="utf-8">
        <script>
          function pandaPost(m) { try { window.chrome.webview.postMessage(m); } catch (e) {} }
          let pandaCap = null;
          window.pandaSolve = function () {
            try {
              if (!window.Cap) { pandaPost({ type: "error", message: "Cap widget did not load" }); return; }
              if (!pandaCap) pandaCap = new window.Cap({ apiEndpoint: "{{ApiEndpoint}}" });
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
        <script src="{{WidgetSrc}}" integrity="{{WidgetSri}}" crossorigin="anonymous"
                onload="pandaPost({ type: 'ready' })" onerror="pandaPost({ type: 'loadError' })"></script>
        </head><body></body></html>
        """;
}
