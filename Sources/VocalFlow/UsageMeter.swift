import Combine
import Foundation

/// How much speech-to-text this Mac has used today, for the sidebar's meter (Kivi-style card).
/// Counted the way Panda's server caps it (superduperfast `panda/listen.rs` `DAILY_STREAM_SECS`):
/// per stream, so a meeting's mic and system-audio streams both count, per day in India time
/// (resetting at midnight IST). An estimate from this Mac's dictations and recordings; the server
/// is the judge, and when it says the day is used up (`PandaBackend.dailyLimitReached`) the meter
/// shows full.
@MainActor
final class UsageMeter: ObservableObject {
    static let shared = UsageMeter()

    /// The server's daily cap on streamed time for Basic (the default until the plan is known).
    nonisolated static let dailyLimit: TimeInterval = 12 * 60 * 60

    /// This account's cap, from its plan (Billing.swift): 12 h on Basic, 16 h on Business, nil
    /// (no cap) on Enterprise. One cap per account, the same in every workspace.
    @Published var limit: TimeInterval? = UsageMeter.dailyLimit

    private enum Key {
        static let seconds = "usage_stream_seconds"          // [India day "yyyy-MM-dd": seconds]
        static let usedUp = "usage_limit_reached_day"        // India day the server said "used up"
    }

    private let defaults: UserDefaults
    /// Recordings still running: when they started and how many streams they use.
    private var running: [UUID: (start: Date, streams: Int)] = [:]
    private var observer: NSObjectProtocol?
    /// Changes whenever the numbers do, so views redraw.
    @Published private(set) var revision = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        observer = NotificationCenter.default.addObserver(
            forName: PandaBackend.dailyLimitReached, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.markUsedUp() }
        }
    }

    // MARK: - Recording time

    /// A meeting recording started with `streams` streams; pass the token to `end`.
    func begin(streams: Int, now: Date = Date()) -> UUID {
        let token = UUID()
        running[token] = (now, max(1, streams))
        revision += 1
        return token
    }

    /// A recording stopped: its time, once per stream, goes to the day it started.
    func end(_ token: UUID?, now: Date = Date()) {
        guard let token, let recording = running.removeValue(forKey: token) else { return }
        add(now.timeIntervalSince(recording.start) * Double(recording.streams), startedAt: recording.start)
    }

    /// One stream that ran `seconds` and ended `now` (a dictation).
    func add(_ seconds: TimeInterval, endedAt now: Date = Date()) {
        add(seconds, startedAt: now.addingTimeInterval(-seconds))
    }

    private func add(_ seconds: TimeInterval, startedAt start: Date) {
        guard seconds > 0 else { return }
        let day = Self.indiaDay(start)
        var days = defaults.dictionary(forKey: Key.seconds) as? [String: Double] ?? [:]
        days[day, default: 0] += seconds
        // A week is plenty; "yyyy-MM-dd" sorts like dates.
        let oldest = Self.indiaDay(start.addingTimeInterval(-6 * 86_400))
        days = days.filter { $0.key >= oldest }
        defaults.set(days, forKey: Key.seconds)
        revision += 1
    }

    /// The server refused for the rest of the day.
    func markUsedUp(now: Date = Date()) {
        defaults.set(Self.indiaDay(now), forKey: Key.usedUp)
        revision += 1
    }

    // MARK: - Reading

    /// Streamed seconds today (India time), running recordings included, at most the limit.
    func usedToday(now: Date = Date()) -> TimeInterval {
        let today = Self.indiaDay(now)
        if defaults.string(forKey: Key.usedUp) == today, let limit { return limit }
        let stored = (defaults.dictionary(forKey: Key.seconds) as? [String: Double])?[today] ?? 0
        let live = running.values
            .filter { Self.indiaDay($0.start) == today }
            .reduce(0) { $0 + max(0, now.timeIntervalSince($1.start)) * Double($1.streams) }
        let used = stored + live
        return limit.map { min($0, used) } ?? used
    }

    /// "1h 20m of 12h today", or "Today's limit used up" (it fits the sidebar card).
    func summary(now: Date = Date()) -> String {
        let used = usedToday(now: now)
        guard let limit else { return "\(Self.duration(used)) today" }
        if used >= limit { return "Today's limit used up" }
        return "\(Self.duration(used)) of \(Self.duration(limit)) today"
    }

    /// The day `date` falls on in India ("yyyy-MM-dd"), when the server's caps reset.
    nonisolated static func indiaDay(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Kolkata")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// "0m", "45m", "2h", "1h 20m".
    nonisolated static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds) / 60)
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return "\(rest)m" }
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }
}
