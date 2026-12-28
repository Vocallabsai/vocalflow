import Foundation

/// What the AgentPanda browser extension has reported from Google Meet, Zoom or Teams in Chrome (or
/// `DesktopCallReader` from the Zoom and Teams apps, in the same messages): who's in the call and when it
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
    private(set) var source: CallSource = .meet
    /// Since when the list has been missing people the call counts (Zoom shows only the tiles that
    /// fit), and whether that ever lasted, so one listed name can't be taken for a one-to-one call.
    private var incompleteSince: TimeInterval?
    private var wasIncomplete = false
    var listsEveryone: Bool { incompleteSince == nil && !wasIncomplete }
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

    /// A stretch someone was in the call, for the attendance list.
    private struct Visit {
        var name: String
        let start: TimeInterval
        /// Since when they haven't been listed; nil while they are.
        var goneAt: TimeInterval?
        var ending = Attendee.Ending.stayed
        /// Which call, so the same person in the next call gets a new visit.
        let call: Int
    }

    private var visits: [String: [Visit]] = [:]
    private var call = 0
    private var callEndedAt: TimeInterval?
    /// Out of the list this briefly is a reconnect, not leaving and coming back.
    private static let briefly: TimeInterval = 60

    /// Applies one message from the extension. Returns false for one it doesn't know.
    @discardableResult
    mutating func apply(_ message: [String: Any]) -> Bool {
        guard let type = message["type"] as? String else { return false }
        let at = Self.seconds(message["at"]) ?? Date().timeIntervalSince1970
        switch type {
        case "meeting":
            let joined = (message["state"] as? String) == "joined"
            if joined {
                let before = (source, meetingCode)
                arrive(from: message)
                let code = (message["code"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                // Back in the same call soon after (a reload, a dropped connection) goes on.
                // Teams and the Mac apps give no meeting code, so there only a brief gap counts.
                let gap = code == nil ? Self.briefly : 600
                let same = before == (source, code) && (callEndedAt.map { at - $0 < gap } ?? true)
                if !same { endVisits(at: at); call += 1 }
                callEndedAt = nil
                incompleteSince = nil
                wasIncomplete = false
                if let code = message["code"] as? String, !code.isEmpty { meetingCode = code }
                if let title = message["title"] as? String, !title.isEmpty { meetingTitle = title }
            } else {
                closeAll(at: at)
                endVisits(at: at)
                callEndedAt = at
                // Everyone still listed was there until now.
                for name in people.values {
                    if let seen = listed[name] { listed[name] = (seen.first, max(seen.last, at)) }
                }
                people = [:]
            }
            inMeeting = joined
        case "roster":
            arrive(from: message)
            if message["complete"] as? Bool == false {
                incompleteSince = incompleteSince ?? at
            } else if let since = incompleteSince {
                // A few seconds behind is someone joining.
                if at - since > 10 { wasIncomplete = true }
                incompleteSince = nil
            }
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
            // Meet's own count is a separate field (extension 0.2.0): `complete` is always true there.
            let counted = message["counted"] as? Bool ?? (source != .meet && message["complete"] as? Bool == true)
            attend(Array(current.values) + [me?.name].compactMap { $0 }, counted: counted, at: at)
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

    /// Who was in the call between `from` and `to`, with each stretch they were there. `user` is the
    /// user's own name in the call, when known.
    func attendance(from: TimeInterval, to: TimeInterval, user: String?) -> [Attendee] {
        let people = visits.values.compactMap { list -> Attendee? in
            let stays = list.compactMap { visit -> Attendee.Stay? in
                let end = min(visit.goneAt ?? to, to)
                guard visit.start <= to, end >= from else { return nil }
                return Attendee.Stay(start: Date(timeIntervalSince1970: visit.start), end: Date(timeIntervalSince1970: end),
                                     ending: end < (visit.goneAt ?? to) ? .stayed : visit.ending)
            }
            guard let name = list.last?.name, !stays.isEmpty else { return nil }
            return Attendee(name: name, isMe: user.map { $0.caseInsensitiveCompare(name) == .orderedSame } ?? false, stays: stays)
        }
        return Attendee.sorted(people)
    }

    /// Forgets what's older than `cutoff`, so a long-running app doesn't grow without bound.
    mutating func prune(before cutoff: TimeInterval) {
        spans.removeAll { $0.end < cutoff }
        listed = listed.filter { $0.value.last >= cutoff }
        visits = visits.mapValues { $0.filter { ($0.goneAt ?? .infinity) >= cutoff } }.filter { !$0.value.isEmpty }
    }

    // MARK: - Helpers

    /// Takes one list of names. Calls draw only the tiles that fit, so someone missing has left for
    /// sure only when the call's own count says the list is everyone (`counted`).
    private mutating func attend(_ names: [String], counted: Bool, at: TimeInterval) {
        var here: Set<String> = []
        for name in names {
            let key = name.lowercased()
            here.insert(key)
            var list = visits[key] ?? []
            if var last = list.last, last.call == call,
               last.goneAt == nil || last.ending != .left || at - (last.goneAt ?? at) <= Self.briefly {
                last.name = name
                last.goneAt = nil
                last.ending = .stayed
                list[list.count - 1] = last
            } else {
                list.append(Visit(name: name, start: at, call: call))
            }
            visits[key] = list
        }
        for (key, list) in visits where !here.contains(key) {
            guard var last = list.last, last.call == call, last.goneAt == nil || last.ending == .lastSeen else { continue }
            last.goneAt = last.goneAt ?? at
            last.ending = counted ? .left : .lastSeen
            visits[key]?[list.count - 1] = last
        }
    }

    /// The user's call is over: whoever was still there stayed to the end.
    private mutating func endVisits(at: TimeInterval) {
        for (key, list) in visits {
            guard let last = list.last, last.goneAt == nil else { continue }
            visits[key]?[list.count - 1].goneAt = at
        }
    }

    /// A call in another app: the user may have another name there, and it isn't that meeting.
    /// Messages without `app` are Google Meet's (extension 0.1.8 and older).
    private mutating func arrive(from message: [String: Any]) {
        let from = (message["app"] as? String).flatMap(CallSource.init(rawValue:)) ?? .meet
        guard from != source else { return }
        source = from
        me = nil
        meetingCode = nil
        meetingTitle = nil
    }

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
