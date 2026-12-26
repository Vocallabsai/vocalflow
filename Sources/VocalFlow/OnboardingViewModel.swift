import AppKit
import AVFoundation
import ApplicationServices
import Combine

/// Microphone + Accessibility status for the setup flow (`OnboardingFlow`): tracked live,
/// requested *in context* (from a button the user taps, not a cold prompt), and `onReady`
/// fires once Accessibility is granted so the app can start listening for the hotkey.
/// No API keys: speech-to-text and AI run on AgentPanda's server.
final class OnboardingViewModel: ObservableObject {
    @Published var micGranted = false
    @Published var axGranted = false

    /// Fired when a permission newly flips to granted — used to bring the window back to the
    /// front (the user was just in System Settings).
    var onGrantDetected: (() -> Void)?

    private let onReady: () -> Void
    private var readyFired = false
    private var pollTimer: Timer?

    init(onReady: @escaping () -> Void) {
        self.onReady = onReady
        refresh()
    }

    /// Poll while visible so ✓s flip live when the user grants a permission in System
    /// Settings (which sends no callback to us).
    func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func stopPolling() { pollTimer?.invalidate(); pollTimer = nil }

    func refresh() {
        let wasMic = micGranted, wasAx = axGranted
        micGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        axGranted = AXIsProcessTrusted()
        if (!wasMic && micGranted) || (!wasAx && axGranted) { onGrantDetected?() }
        if axGranted { fireReady() }
    }

    private func fireReady() {
        guard !readyFired else { return }
        readyFired = true
        onReady()
    }

    func requestMic() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            micGranted = true
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                DispatchQueue.main.async { self?.refresh() }
            }
        default: // denied/restricted — the prompt won't reappear, so send them to Settings
            NSWorkspace.shared.open(SystemPrefsURL.microphone)
        }
    }

    func requestAccessibility() {
        // Prompt (shows the system "grant Accessibility" dialog if there's no entry yet)…
        let options: NSDictionary = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options)
        // …and open the pane directly so it's one click either way.
        NSWorkspace.shared.open(SystemPrefsURL.accessibility)
        startPolling()
    }
}
