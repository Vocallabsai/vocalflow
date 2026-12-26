import Foundation

/// What the AgentPanda browser extension has reported from Google Meet: who's in the call and when Meet
/// showed each of them speaking (timing only; no captions). `MeetExtensionBridge` feeds it the
/// extension's messages; `MeetingRecorder` reads a recording's time window from it for
/// `SpeakerNamer`. Pure (no clock, no I/O). Times are seconds since 1970; messages carry
/// milliseconds (`Date.now()` in the browser, the same clock as this Mac's).
///
/// Message format (one JSON object per WebSocket text frame) is documented in extension/README.md.
struct MeetTimeline {
    struct Participant: Equatable {
        let id: String
        let name: String
    }

    /// A Meet participant and when Meet showed them speaking.
    struct Span: Equatable {
        let id: String
        let name: String
        let start: TimeInterval
        let end: TimeInterval
    }

    private(set) var inMeeting = false
    private(set) var meetingCode: String?
    private(set) var meetingTitle: String?
    private(set) var me: Participant?
    /// Everyone else Meet currently lists, by participant id.
    private(set) var people: [String: String] = [:]
    private(set) var spans: [Span] = []
    /// Who speaks right now: participant id → (name, since).
    private var speaking: [String: (name: String, start: TimeInterval)] = [:]
    /// When each other participant was first and last listed.
    private var listed: [String: (first: TimeInterval, last: TimeInterval)] = [:]

    /// Applies one message from the extension. Returns false for one it doesn't know.
    @discardableResult
    mutating func apply(_ message: [String: Any]) -> Bool {
        guard let type = message["type"] as? String else { return false }
        let at = Self.seconds(message["at"]) ?? Date().timeIntervalSince1970
        switch type {
        case "meeting":
            let joined = (message["state"] as? String) == "joined"
            if joined {
                if let code = message["code"] as? String, !code.isEmpty { meetingCode = code }
                if let title = message["title"] as? String, !title.isEmpty { meetingTitle = title }
            } else {
                closeAll(at: at)
                // Everyone still listed was there until now.
                for name in people.values {
                    if let seen = listed[name] { listed[name] = (seen.first, max(seen.last, at)) }
                }
                people = [:]
            }
            inMeeting = joined
        case "roster":
            // The user may come without an id (their name from the account button only).
            if let me = message["self"] as? [String: Any] {
                let name = SpeakerNamer.clean(me["name"] as? String ?? "")
                if !name.isEmpty { self.me = Participant(id: me["id"] as? String ?? "", name: name) }
            }
            var current: [String: String] = [:]
            for case let entry as [String: Any] in message["people"] as? [Any] ?? [] {
                guard let p = Self.participant(entry), !isMe(id: p.id, name: p.name) else { continue }
                current[p.id] = p.name
                let seen = listed[p.name]
                listed[p.name] = (seen?.first ?? at, max(seen?.last ?? at, at))
            }
            people = current
            inMeeting = true
        case "speaking":
            guard let id = message["id"] as? String, !id.isEmpty else { return false }
            let name = SpeakerNamer.clean(message["name"] as? String ?? people[id] ?? "")
            if message["on"] as? Bool == true {
                if speaking[id] == nil { speaking[id] = (name, at) }
            } else if let open = speaking.removeValue(forKey: id) {
                let finalName = name.isEmpty ? open.name : name
                if at > open.start, !finalName.isEmpty {
                    spans.append(Span(id: id, name: finalName, start: open.start, end: at))
                }
            }
        case "caption":
            // Extension 0.1.2 and older also sent Meet's captions. Names now come from speaker
            // timing only, so their text is dropped unread.
            break
        case "hello", "ping":
            break
        default:
            return false
        }
        return true
    }

    /// Meet's speaking spans for the other side between `from` and `to` (spans still open end at
    /// `now`). The user's own tile is left out: the mic already says which lines are theirs.
    func speakingSpans(from: TimeInterval, to: TimeInterval, now: TimeInterval) -> [SpeakerNamer.Span] {
        let open = speaking.map { Span(id: $0.key, name: $0.value.name, start: $0.value.start, end: now) }
        return (spans + open)
            .filter { $0.end >= from && $0.start <= to && !$0.name.isEmpty && !isMe(id: $0.id, name: $0.name) }
            .map { SpeakerNamer.Span(name: $0.name, start: $0.start, end: $0.end) }
    }

    /// Everyone on the other side Meet listed between `from` and `to`. Whoever is on the latest list
    /// of a call that's still on counts as there until now: the extension stops sending lists while
    /// the Meet tab is hidden (Chrome stops drawing Meet's tiles), and a recording watched from
    /// Panda's window got no names on 2026-12-19 because the last list predated it.
    func remoteNames(from: TimeInterval, to: TimeInterval) -> [String] {
        let present = inMeeting ? Set(people.values) : []
        return listed
            .filter { ($0.value.last >= from - 10 || present.contains($0.key)) && $0.value.first <= to }
            .map(\.key).sorted()
    }

    /// Forgets what's older than `cutoff`, so a long-running app doesn't grow without bound.
    mutating func prune(before cutoff: TimeInterval) {
        spans.removeAll { $0.end < cutoff }
        listed = listed.filter { $0.value.last >= cutoff }
    }

    // MARK: - Helpers

    private func isMe(id: String?, name: String) -> Bool {
        guard let me else { return false }
        if let id, !me.id.isEmpty, id == me.id { return true }
        return !me.name.isEmpty && SpeakerNamer.clean(name).caseInsensitiveCompare(me.name) == .orderedSame
    }

    private mutating func closeAll(at time: TimeInterval) {
        for (id, open) in speaking where time > open.start && !open.name.isEmpty {
            spans.append(Span(id: id, name: open.name, start: open.start, end: time))
        }
        speaking = [:]
    }

    private static func participant(_ entry: [String: Any]) -> Participant? {
        guard let id = entry["id"] as? String, !id.isEmpty else { return nil }
        let name = SpeakerNamer.clean(entry["name"] as? String ?? "")
        return name.isEmpty ? nil : Participant(id: id, name: name)
    }

    /// Milliseconds since 1970 (a JSON number) → seconds.
    private static func seconds(_ value: Any?) -> TimeInterval? {
        (value as? NSNumber).map { $0.doubleValue / 1000 }
    }
}
