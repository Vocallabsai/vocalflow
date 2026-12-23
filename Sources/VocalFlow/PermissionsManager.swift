import AppKit
import AVFoundation
import ApplicationServices

class PermissionsManager {
    func requestPermissionsIfNeeded(completion: @escaping () -> Void) {
        checkMicrophonePermission { [weak self] micGranted in
            guard micGranted else {
                self?.showAlert(
                    title: "Microphone Access Required",
                    message: "AgentPanda needs microphone access to record your speech.\n\nGo to System Settings → Privacy & Security → Microphone and enable AgentPanda.",
                    actionTitle: "Open System Settings",
                    action: {
                        NSWorkspace.shared.open(SystemPrefsURL.microphone)
                    }
                )
                return
            }

            guard let self else { return }
            let trusted = AXIsProcessTrusted()
            NSLog("AgentPanda: Accessibility trusted at launch: \(trusted)")
            guard !trusted else {
                completion()
                return
            }
            // Start the hotkey as soon as access is turned on — no relaunch needed.
            self.pollForAccessibility(attempts: 600) { [weak self] in
                self?.closeAlerts()
                completion()
            }
            // Dictation-only permission: remind at most once a day ("Later" snoozes).
            guard !Self.accessibilityReminderSnoozed else { return }
            self.showAlert(
                title: "Turn on Accessibility for dictation",
                message: """
                AgentPanda needs Accessibility access to notice your dictation hotkey and type the text for you. Meeting notes work without it.

                Click “Open System Settings”, then switch on AgentPanda in the list. This reminder closes by itself once it's on.

                If AgentPanda is listed but already on and dictation still doesn't work, remove it (select it, press −) and add this copy again:
                \(Bundle.main.bundlePath)
                """,
                actionTitle: "Open System Settings",
                action: {
                    // Asking with the prompt option is what adds *this* build to the list.
                    let options: NSDictionary = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
                    _ = AXIsProcessTrustedWithOptions(options)
                    NSWorkspace.shared.open(SystemPrefsURL.accessibility)
                },
                onLater: { Self.snoozeAccessibilityReminder() }
            )
        }
    }

    // MARK: - Reminder snooze

    /// UserDefaults key (dictation reminders only; not a user setting).
    private static let snoozeKey = "accessibility_reminder_snoozed_until"

    private static var accessibilityReminderSnoozed: Bool {
        let until = UserDefaults.standard.double(forKey: snoozeKey)
        return until > Date().timeIntervalSince1970
    }

    private static func snoozeAccessibilityReminder() {
        UserDefaults.standard.set(Date().addingTimeInterval(24 * 60 * 60).timeIntervalSince1970, forKey: snoozeKey)
    }

    private func checkMicrophonePermission(completion: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            completion(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async { completion(granted) }
            }
        case .denied, .restricted:
            completion(false)
        @unknown default:
            completion(false)
        }
    }

    /// Checks once a second (up to `attempts` seconds) and calls `completion` once trusted.
    private func pollForAccessibility(attempts: Int, completion: @escaping () -> Void) {
        guard attempts > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            if AXIsProcessTrusted() {
                completion()
            } else {
                self?.pollForAccessibility(attempts: attempts - 1, completion: completion)
            }
        }
    }

    /// Reminders currently on screen, kept alive until dismissed.
    private var openAlerts: [PermissionAlert] = []

    /// Shows the permission reminder as a **non-modal**, floating panel.
    ///
    /// It used to be `NSAlert.runModal()`, which blocks every other window in the
    /// app until answered — and the notes window opening at launch could cover the
    /// alert, leaving the whole app (including a meeting's Stop button) unclickable
    /// with no visible reason. Floating keeps it on top; non-modal keeps the rest
    /// of the app usable, since only dictation needs these permissions.
    private func showAlert(
        title: String,
        message: String,
        actionTitle: String,
        action: @escaping () -> Void,
        onLater: (() -> Void)? = nil
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.openAlerts.contains(where: { $0.title == title }) else { return }
            let alert = PermissionAlert(title: title, message: message, actionTitle: actionTitle,
                                        action: action, onLater: onLater) { [weak self] closed in
                self?.openAlerts.removeAll { $0 === closed }
            }
            self.openAlerts.append(alert)
            alert.show()
        }
    }

    private func closeAlerts() {
        DispatchQueue.main.async { [weak self] in
            self?.openAlerts.forEach { $0.close() }
        }
    }
}

/// An NSAlert presented as an ordinary floating window instead of a modal session.
/// NSAlert's buttons normally end the modal session, so they're re-targeted here.
private final class PermissionAlert: NSObject {
    let title: String
    private let alert = NSAlert()
    private let action: () -> Void
    private let onLater: (() -> Void)?
    private let onClose: (PermissionAlert) -> Void

    init(title: String, message: String, actionTitle: String,
         action: @escaping () -> Void, onLater: (() -> Void)? = nil,
         onClose: @escaping (PermissionAlert) -> Void) {
        self.title = title
        self.action = action
        self.onLater = onLater
        self.onClose = onClose
        super.init()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: actionTitle)
        alert.addButton(withTitle: "Later")
        alert.buttons[0].target = self
        alert.buttons[0].action = #selector(primaryPressed)
        alert.buttons[1].target = self
        alert.buttons[1].action = #selector(laterPressed)
        alert.buttons[1].keyEquivalent = "\u{1b}" // Esc
    }

    func show() {
        alert.layout()
        let window = alert.window
        window.level = .floating
        window.hidesOnDeactivate = false
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        alert.window.orderOut(nil)
        onClose(self)
    }

    @objc private func primaryPressed() {
        action()
        close()
    }

    @objc private func laterPressed() {
        onLater?()
        close()
    }
}
