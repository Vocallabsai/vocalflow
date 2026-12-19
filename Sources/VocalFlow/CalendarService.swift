import EventKit
import Foundation
import os.log

private let calendarLogger = Logger(subsystem: "com.vocalflow.app", category: "calendar")

/// A calendar event worth taking notes in.
struct UpcomingMeeting: Identifiable, Equatable {
    let id: String            // EKEvent.calendarItemIdentifier (stable across edits)
    let title: String
    let start: Date
    let end: Date
    let calendarTitle: String
    let calendarColor: CGColor?
    let attendeeCount: Int
    let videoLink: URL?

    var hasParticipantsOrLink: Bool { attendeeCount > 0 || videoLink != nil }
}

/// Reads meetings from the Mac's Calendar (which includes Google/Outlook accounts
/// added in System Settings → Internet Accounts). Read-only.
@MainActor
final class CalendarService: ObservableObject {
    @Published private(set) var isAuthorized = false
    @Published private(set) var accessDenied = false
    @Published private(set) var calendars: [EKCalendar] = []
    /// Upcoming timed events in the next few days, filtered by the user's settings.
    @Published private(set) var upcoming: [UpcomingMeeting] = []

    private let appState: AppState
    private let store = EKEventStore()
    private var changeObserver: NSObjectProtocol?
    private var refreshTimer: Timer?
    /// Two weeks, for Home's "Coming up" pages (‹ ›).
    static let lookaheadDays = 14

    init(appState: AppState) {
        self.appState = appState
        updateAuthorization()
        changeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: store, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
        // Keep "Coming up" current as meetings start and end.
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
        reload()
    }

    func requestAccess() async {
        appState.calendarDisconnected = false
        do {
            if #available(macOS 14.0, *) {
                _ = try await store.requestFullAccessToEvents()
            } else {
                _ = try await store.requestAccess(to: .event)
            }
        } catch {
            calendarLogger.error("Calendar access request failed: \(error.localizedDescription, privacy: .public)")
        }
        updateAuthorization()
        reload()
    }

    /// "Disconnect" in Settings: stop reading events now, and take back macOS's calendar access
    /// for Panda (`tccutil reset`, which needs no admin rights for the user's own app), so
    /// connecting again asks afresh.
    func disconnect() {
        appState.calendarDisconnected = true
        reload()
        let bundleID = Bundle.main.bundleIdentifier ?? "com.vocalflow.app"
        let reset = Process()
        reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        reset.arguments = ["reset", "Calendar", bundleID]
        reset.terminationHandler = { process in
            calendarLogger.notice("Calendar disconnected; tccutil reset exited \(process.terminationStatus)")
        }
        do {
            try reset.run()
        } catch {
            calendarLogger.error("Couldn't reset calendar access: \(error.localizedDescription, privacy: .public)")
        }
    }

    func setCalendar(_ calendar: EKCalendar, visible: Bool) {
        if visible {
            appState.hiddenCalendarIDs.remove(calendar.calendarIdentifier)
        } else {
            appState.hiddenCalendarIDs.insert(calendar.calendarIdentifier)
        }
        reload()
    }

    func reload() {
        updateAuthorization()
        guard isAuthorized else {
            calendars = []
            upcoming = []
            return
        }
        calendars = store.calendars(for: .event).sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        let visible = calendars.filter { !appState.hiddenCalendarIDs.contains($0.calendarIdentifier) }
        guard !visible.isEmpty else {
            upcoming = []
            return
        }
        let now = Date()
        let end = Calendar.current.date(byAdding: .day, value: Self.lookaheadDays, to: Calendar.current.startOfDay(for: now)) ?? now
        let predicate = store.predicateForEvents(withStart: now.addingTimeInterval(-60 * 60), end: end, calendars: visible)
        upcoming = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.endDate > now && $0.status != .canceled }
            .map(Self.meeting(from:))
            .filter { appState.showEventsWithoutParticipants || $0.hasParticipantsOrLink }
            .sorted { $0.start < $1.start }
    }

    func meeting(id: String) -> UpcomingMeeting? { upcoming.first { $0.id == id } }

    private func updateAuthorization() {
        if appState.calendarDisconnected {
            isAuthorized = false
            accessDenied = false
            return
        }
        let status = EKEventStore.authorizationStatus(for: .event)
        if #available(macOS 14.0, *) {
            isAuthorized = status == .fullAccess
        } else {
            isAuthorized = status == .authorized
        }
        accessDenied = status == .denied || status == .restricted
    }

    private static func meeting(from event: EKEvent) -> UpcomingMeeting {
        UpcomingMeeting(
            id: event.calendarItemIdentifier,
            title: (event.title ?? "").isEmpty ? "Untitled meeting" : event.title,
            start: event.startDate,
            end: event.endDate,
            calendarTitle: event.calendar.title,
            calendarColor: event.calendar.cgColor,
            attendeeCount: event.attendees?.count ?? 0,
            videoLink: videoLink(in: event)
        )
    }

    /// Zoom / Meet / Teams / Webex link from the event's URL, location or notes.
    nonisolated static func videoLink(in event: EKEvent) -> URL? {
        let candidates = [event.url?.absoluteString, event.location, event.notes].compactMap { $0 }
        return candidates.lazy.compactMap(videoLink(inText:)).first
    }

    nonisolated static func videoLink(inText text: String) -> URL? {
        let hosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com", "whereby.com"]
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for match in detector.matches(in: text, range: range) {
            if let url = match.url, let host = url.host?.lowercased(),
               hosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
                return url
            }
        }
        return nil
    }
}
