import AppKit
import Combine
import CoreAudio
import Foundation
@preconcurrency import UserNotifications
import os.log

private let notifyLogger = Logger(subsystem: "com.vocalflow.app", category: "notifications")

/// Apps commonly used for calls, offered in Settings → Notifications to mute
/// "meeting detected" alerts per app.
struct CallApp: Identifiable, Hashable {
    let bundleID: String
    let name: String
    var id: String { bundleID }

    static let common: [CallApp] = [
        CallApp(bundleID: "us.zoom.xos", name: "Zoom"),
        CallApp(bundleID: "com.microsoft.teams2", name: "Microsoft Teams"),
        CallApp(bundleID: "com.google.Chrome", name: "Google Chrome"),
        CallApp(bundleID: "com.apple.Safari", name: "Safari"),
        CallApp(bundleID: "company.thebrowser.Browser", name: "Arc"),
        CallApp(bundleID: "org.mozilla.firefox", name: "Firefox"),
        CallApp(bundleID: "com.tinyspeck.slackmacgap", name: "Slack"),
        CallApp(bundleID: "com.apple.FaceTime", name: "FaceTime"),
        CallApp(bundleID: "net.whatsapp.WhatsApp", name: "WhatsApp"),
        CallApp(bundleID: "com.hnc.Discord", name: "Discord"),
        CallApp(bundleID: "Cisco-Systems.Spark", name: "Webex"),
    ]

    /// "com.google.Chrome.helper.Renderer" → "com.google.Chrome" so helper
    /// processes match their app.
    static func normalize(_ bundleID: String) -> String {
        // Safari (and other WebKit apps) capture audio in WebKit's GPU/WebContent process.
        if bundleID.hasPrefix("com.apple.WebKit") { return "com.apple.Safari" }
        if let range = bundleID.range(of: ".helper", options: .caseInsensitive) {
            return String(bundleID[..<range.lowerBound])
        }
        return bundleID
    }
}

/// Watches the default microphone; when another app starts using it (a call
/// starting), reports which app. Polls the HAL every few seconds — cheap, and
/// avoids per-device listener bookkeeping as devices change.
@MainActor
final class MeetingDetector {
    /// Called once per mic session started by another app.
    var onCallStarted: ((_ app: CallApp?) -> Void)?

    private var timer: Timer?
    private var micWasBusy = false

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        micWasBusy = false
    }

    private func poll() {
        let others = Self.otherAppsUsingMicrophone()
        let busy = others.map { !$0.isEmpty } ?? Self.defaultInputIsRunning()
        if busy && !micWasBusy {
            onCallStarted?(others?.first)
        }
        micWasBusy = busy
    }

    /// Apps other than VocalFlow currently capturing audio (macOS 14.2+), or nil
    /// when the process API isn't available.
    static func otherAppsUsingMicrophone() -> [CallApp]? {
        guard #available(macOS 14.2, *) else { return nil }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else {
            return nil
        }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &processes) == noErr else {
            return nil
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var apps: [CallApp] = []
        for process in processes {
            var running: UInt32 = 0
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            var runningAddress = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput,
                                                            mScope: kAudioObjectPropertyScopeGlobal,
                                                            mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(process, &runningAddress, 0, nil, &runningSize, &running) == noErr,
                  running != 0 else { continue }

            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            var pidAddress = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID,
                                                        mScope: kAudioObjectPropertyScopeGlobal,
                                                        mElement: kAudioObjectPropertyElementMain)
            AudioObjectGetPropertyData(process, &pidAddress, 0, nil, &pidSize, &pid)
            if pid == ownPID { continue }

            var bundle: Unmanaged<CFString>?
            var bundleSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            var bundleAddress = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID,
                                                           mScope: kAudioObjectPropertyScopeGlobal,
                                                           mElement: kAudioObjectPropertyElementMain)
            var bundleID = ""
            if AudioObjectGetPropertyData(process, &bundleAddress, 0, nil, &bundleSize, &bundle) == noErr,
               let bundle {
                bundleID = bundle.takeRetainedValue() as String
            }
            let normalized = CallApp.normalize(bundleID)
            if normalized == Bundle.main.bundleIdentifier { continue }
            // Only real apps the user runs count as calls — not system services that
            // listen to the mic (Siri/dictation's CoreSpeech, accessibility, etc.).
            guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: normalized)
                .first(where: { $0.activationPolicy == .regular }) else { continue }
            let name = CallApp.common.first { $0.bundleID == normalized }?.name
                ?? running.localizedName
                ?? normalized
            apps.append(CallApp(bundleID: normalized, name: name))
        }
        return apps
    }

    /// Fallback for macOS < 14.2: is the default input device in use by anyone?
    /// (Can't tell which app, so system services may occasionally count.)
    static func defaultInputIsRunning() -> Bool {
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr else {
            return false
        }
        var running: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr else { return false }
        return running != 0
    }
}

/// Identifiers shared by the notifier and its (nonisolated) delegate callbacks.
private enum NotificationID {
    /// One "take notes?" notice for the call going on: a newer one replaces it.
    static let detectedCall = "vocalflow-detected-call"
    static let category = "VOCALFLOW_MEETING"
    static let takeNotesAction = "TAKE_NOTES"
    static let scheduledPrefix = "vocalflow-meeting-"
}

/// Meeting notifications: "starts in 1 minute" for calendar events and
/// "meeting detected" when a call starts. Both offer a "Take notes" action.
@MainActor
final class MeetingNotifier: NSObject, UNUserNotificationCenterDelegate {
    /// Start (or open) notes — for a calendar event, or a fresh note if nil.
    var onTakeNotes: ((_ calendarEventID: String?, _ title: String?) -> Void)?

    private let appState: AppState
    private let calendar: CalendarService
    private let recorder: MeetingRecorder
    private let detector = MeetingDetector()
    private let center = UNUserNotificationCenter.current()
    private var meetNotices = MeetJoinNotices()
    private var cancellables = Set<AnyCancellable>()


    init(appState: AppState, calendar: CalendarService, recorder: MeetingRecorder) {
        self.appState = appState
        self.calendar = calendar
        self.recorder = recorder
        super.init()
        center.delegate = self
        let takeNotes = UNNotificationAction(identifier: NotificationID.takeNotesAction, title: "Take notes",
                                             options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: NotificationID.category, actions: [takeNotes], intentIdentifiers: [])
        ])

        detector.onCallStarted = { [weak self] app in self?.callStarted(app) }

        // Re-plan scheduled notifications whenever meetings or settings change.
        calendar.$upcoming
            .combineLatest(appState.$notifyScheduledMeetings)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] meetings, enabled in self?.reschedule(meetings, enabled: enabled) }
            .store(in: &cancellables)

        appState.$notifyDetectedMeetings
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in
                if enabled { self?.detector.start() } else { self?.detector.stop() }
            }
            .store(in: &cancellables)
    }

    /// Ask for notification permission (macOS shows the prompt once).
    func requestAuthorizationIfNeeded() {
        guard appState.notifyScheduledMeetings || appState.notifyDetectedMeetings else { return }
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            if let error {
                notifyLogger.error("Notification permission error: \(error.localizedDescription, privacy: .public)")
            } else {
                notifyLogger.info("Notification permission granted: \(granted)")
            }
        }
    }

    // MARK: - Scheduled meetings

    private func reschedule(_ meetings: [UpcomingMeeting], enabled: Bool) {
        center.getPendingNotificationRequests { [center] requests in
            let ours = requests.map(\.identifier).filter { $0.hasPrefix(NotificationID.scheduledPrefix) }
            center.removePendingNotificationRequests(withIdentifiers: ours)
        }
        guard enabled else { return }
        let now = Date()
        for meeting in meetings {
            let fireIn = meeting.start.addingTimeInterval(-60).timeIntervalSince(now)
            guard fireIn > 1, fireIn < 24 * 60 * 60 else { continue }
            let content = UNMutableNotificationContent()
            content.title = meeting.title
            content.body = "Starts in 1 minute — take notes with AgentPanda"
            content.sound = .default
            content.categoryIdentifier = NotificationID.category
            content.userInfo = ["eventID": meeting.id, "title": meeting.title]
            let request = UNNotificationRequest(
                identifier: NotificationID.scheduledPrefix + meeting.id,
                content: content,
                trigger: UNTimeIntervalNotificationTrigger(timeInterval: fireIn, repeats: false)
            )
            center.add(request)
        }
    }

    // MARK: - Detected calls

    private func callStarted(_ app: CallApp?) {
        guard appState.notifyDetectedMeetings, recorder.state == .idle else { return }
        if let app, appState.detectionMutedApps.contains(app.bundleID) { return }
        // Our own dictation also uses the mic on systems without the process API.
        if app == nil, case .recording = appState.recordingState { return }

        // If a calendar meeting is on right now, offer notes for that event.
        let now = Date()
        let current = calendar.upcoming.first { $0.start.addingTimeInterval(-5 * 60) <= now && $0.end > now }

        let content = UNMutableNotificationContent()
        content.title = current?.title ?? "Meeting detected"
        content.body = app.map { "\($0.name) is using your microphone. Take notes?" }
            ?? "A call seems to have started. Take notes?"
        content.sound = .default
        content.categoryIdentifier = NotificationID.category
        var info: [String: String] = [:]
        if let current { info["eventID"] = current.id; info["title"] = current.title }
        content.userInfo = info
        // A Google Meet call the extension just reported already has its own notice.
        if meetNotices.recentlyShown(at: now) { return }
        center.add(UNNotificationRequest(identifier: NotificationID.detectedCall, content: content, trigger: nil))
        meetNotices.micNoticeShown(at: now)
        notifyLogger.info("Call detected (\(app?.bundleID ?? "unknown app", privacy: .public))")
    }

    /// The browser extension says a call started: offer notes for it, named after the
    /// meeting. It takes the place of the vaguer "Google Chrome is using your microphone" notice
    /// (same identifier), and comes once per meeting (`MeetJoinNotices`).
    func meetCallJoined(code: String?, title: String?, source: CallSource = .meet) {
        guard appState.notifyDetectedMeetings, recorder.state == .idle else { return }
        if appState.detectionMutedApps.contains("com.google.Chrome") { return }
        let now = Date()
        guard meetNotices.shouldShow(code: code, at: now) else { return }
        let current = calendar.upcoming.first { $0.start.addingTimeInterval(-5 * 60) <= now && $0.end > now }

        let content = UNMutableNotificationContent()
        content.title = current?.title ?? title ?? "\(source.name) call"
        content.body = "Take notes with AgentPanda? Names come from \(source.name)."
        // Quiet when it only updates the microphone notice of a moment ago.
        content.sound = meetNotices.micNoticeRecently(at: now) ? nil : .default
        content.categoryIdentifier = NotificationID.category
        var info: [String: String] = [:]
        if let current { info["eventID"] = current.id }
        if let name = current?.title ?? title { info["title"] = name }
        content.userInfo = info
        center.add(UNNotificationRequest(identifier: NotificationID.detectedCall, content: content, trigger: nil))
        notifyLogger.notice("\(source.name, privacy: .public) call offered for notes")
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let eventID = info["eventID"] as? String
        let title = info["title"] as? String
        let isOurs = response.notification.request.content.categoryIdentifier == NotificationID.category
        let tapped = response.actionIdentifier == NotificationID.takeNotesAction
            || response.actionIdentifier == UNNotificationDefaultActionIdentifier
        Task { @MainActor [weak self] in
            if isOurs && tapped { self?.onTakeNotes?(eventID, title) }
        }
        completionHandler()
    }
}

/// When to offer notes for a Google Meet call the extension reported. Pure, tested in
/// `MeetJoinNoticesTests`: once per meeting code in half an hour (the extension may report the
/// same call again after a reload), a call without a code at most every five minutes, and the
/// microphone notice stays quiet for a while after a Meet one.
struct MeetJoinNotices {
    static let perMeeting: TimeInterval = 30 * 60
    static let withoutCode: TimeInterval = 5 * 60
    static let quietAfter: TimeInterval = 2 * 60

    private var shown: [String: Date] = [:]
    private var lastMeet: Date?
    private var lastMic: Date?

    mutating func shouldShow(code: String?, at now: Date) -> Bool {
        let key = code ?? ""
        let wait = code == nil ? Self.withoutCode : Self.perMeeting
        if let last = shown[key], now.timeIntervalSince(last) < wait { return false }
        shown = shown.filter { now.timeIntervalSince($0.value) < Self.perMeeting }
        shown[key] = now
        lastMeet = now
        return true
    }

    /// A Meet notice went out a moment ago: no microphone notice for the same call.
    func recentlyShown(at now: Date) -> Bool {
        lastMeet.map { now.timeIntervalSince($0) < Self.quietAfter } ?? false
    }

    mutating func micNoticeShown(at now: Date) { lastMic = now }

    func micNoticeRecently(at now: Date) -> Bool {
        lastMic.map { now.timeIntervalSince($0) < Self.quietAfter } ?? false
    }
}
