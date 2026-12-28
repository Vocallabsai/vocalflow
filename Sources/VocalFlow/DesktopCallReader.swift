import AppKit
import ApplicationServices
import Foundation
import os.log

private let callLogger = Logger(subsystem: "com.vocalflow.app", category: "desktop-call")

/// Where a call's names come from: the browser extension (Meet, Zoom, Teams in Chrome) or the Zoom
/// and Teams Mac apps (`DesktopCallReader`). Raw values are the extension's `app` field.
enum CallSource: String {
    case meet, zoom, teams

    var name: String {
        switch self {
        case .meet: return "Google Meet"
        case .zoom: return "Zoom"
        case .teams: return "Microsoft Teams"
        }
    }
}

/// One element of a call window, as macOS Accessibility gives it.
struct CallNode {
    var role = ""
    var title = ""
    var label = ""
    var value = ""
    var classes: [String] = []
    var children: [CallNode] = []

    /// What a screen reader would say for it.
    var text: String { [label, value, title].first { !$0.isEmpty } ?? "" }

    func visit(_ body: (CallNode) -> Void) {
        body(self)
        for child in children { child.visit(body) }
    }

    func contains(_ test: (CallNode) -> Bool) -> Bool {
        test(self) || children.contains { $0.contains(test) }
    }
}

/// Who a call window shows, and who it marks as talking.
struct CallSnapshot: Equatable {
    /// The user's name in the call, when the window says which one that is.
    var me: String?
    /// Everyone shown, the user included.
    var people: [String] = []
    var speaking: [String] = []
    /// The call's own count matches `people`. Otherwise someone may be off screen, and one visible
    /// person isn't a one-to-one call.
    var complete = false
    /// The window marks who talks (so nobody marked means silence).
    var marksSpeakers = false
}

/// Zoom's Mac app. Each video tile is an AXTabGroup described
/// "Riya Sharma, Computer audio unmuted, Video on, active speaker"; an open participants list has
/// "Sneha Mishra (Host, me)" rows, and the small sharing window says "Talking: Riya Sharma".
/// Zoom words them in its own language (`CallWords`).
enum ZoomCallParser {
    /// `marksSeen`: Zoom marked a speaker earlier in this call, so an unmarked window means silence.
    static func parse(_ windows: [CallNode], marksSeen: Bool = false) -> CallSnapshot? {
        var tiles: [Tile] = []
        var rows: [(name: String, isMe: Bool)] = []
        var account: String?
        var talking: String?
        var counts: Set<Int> = []
        for window in windows {
            window.visit { node in
                switch node.role {
                case "AXTabGroup":
                    if let tile = tile(node.label) { tiles.append(tile) }
                case "AXOutline":
                    guard CallWords.zoomList.contains(CallWords.normal(node.label)) else { return }
                    node.visit { if $0.role == "AXStaticText", let row = row($0.text) { rows.append(row) } }
                case "AXStaticText":
                    if let name = talker(node.text) { talking = name }
                    if let count = capture(#"^Participants \((\d+)\)$"#, node.text).flatMap({ Int($0) }) { counts.insert(count) }
                case "AXButton":
                    // English in every language, and it goes on when people wait to be let in.
                    if let count = capture(#"^(?:Open|Close) participants panel, (?:closed|opened), (\d+) participants?(?:, .*)?$"#, node.text).flatMap({ Int($0) }) {
                        counts.insert(count)
                    }
                    if let name = accountName(node.text) { account = name }
                default: break
                }
            }
        }
        guard !tiles.isEmpty || !rows.isEmpty || talking != nil else { return nil }

        var snapshot = CallSnapshot()
        snapshot.people = unique(rows.map(\.name) + tiles.map(\.name))
        snapshot.me = rows.first(where: \.isMe)?.name
            ?? account.flatMap { name in snapshot.people.first { $0.caseInsensitiveCompare(name) == .orderedSame } }
        snapshot.complete = counts == [snapshot.people.count]
        snapshot.speaking = unique(tiles.filter(\.isSpeaking).map(\.name))
        if snapshot.speaking.isEmpty, let talking, !talking.contains(",") {
            snapshot.speaking = [talking]
            if !snapshot.people.contains(talking) { snapshot.people.append(talking) }
        }
        snapshot.marksSpeakers = !snapshot.speaking.isEmpty
        // Some Zoom versions mark nobody. Then the only other person with their mic on is who
        // talks, if everyone is in view and we know which tile is the user.
        if snapshot.speaking.isEmpty, !marksSeen, snapshot.complete, let me = snapshot.me {
            let open = unique(tiles.filter { $0.micOn && $0.name != me }.map(\.name))
            if open.count == 1 { snapshot.speaking = open }
        }
        return snapshot
    }

    struct Tile: Equatable {
        let name: String
        let micOn: Bool
        let isSpeaking: Bool
    }

    /// The states come after the name, so a name with a comma in it stays whole.
    static func tile(_ label: String) -> Tile? {
        guard label.count <= 200 else { return nil }
        let parts = CallWords.parts(label)
        for (index, part) in parts.enumerated().dropFirst() {
            let word = CallWords.normal(part)
            let micOn = CallWords.zoomMicOn.contains(word)
            guard micOn || CallWords.zoomMicOff.contains(word) else { continue }
            let speaking = parts[(index + 1)...].contains { CallWords.zoomActive.contains(CallWords.normal($0)) }
            let name = CallWords.head(label, before: part)
            return name.isEmpty ? nil : Tile(name: name, micOn: micOn, isSpeaking: speaking)
        }
        return nil
    }

    /// "Sneha Mishra (Host, me)" → the name, and that it's the user. "Anna (EU)" is a name.
    static func row(_ text: String) -> (name: String, isMe: Bool)? {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.count <= 120 else { return nil }
        guard let (name, tags) = CallWords.bracketed(text),
              tags.allSatisfy({ CallWords.zoomMe.contains($0) || CallWords.zoomRoles.contains($0) }) else { return (text, false) }
        return (name, tags.contains(where: CallWords.zoomMe.contains))
    }

    /// "Talking: Riya Sharma" → "Riya Sharma".
    static func talker(_ text: String) -> String? {
        guard text.count <= 200, let colon = text.firstIndex(where: { ":：".contains($0) }),
              CallWords.zoomTalking.contains(CallWords.normal(text[...colon])) else { return nil }
        let name = CallWords.clean(String(text[text.index(after: colon)...]))
        return name.isEmpty ? nil : name
    }

    /// "Zoom, Sneha Mishra, In a Zoom Meeting, Pro account" → "Sneha Mishra".
    static func accountName(_ text: String) -> String? {
        guard text.hasPrefix("Zoom, "), text.count <= 200 else { return nil }
        let rest = String(text.dropFirst("Zoom, ".count))
        guard let part = CallWords.parts(rest).dropFirst().first(where: { CallWords.zoomInMeeting.contains(CallWords.normal($0)) }) else { return nil }
        return CallWords.head(rest, before: part)
    }

    private static func capture(_ pattern: String, _ text: String) -> String? { match(pattern, text)?[1] }

    private static func match(_ pattern: String, _ text: String) -> [String?]? {
        guard text.count <= 200, let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let found = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<found.numberOfRanges).map { Range(found.range(at: $0), in: text).map { String(text[$0]) } }
    }

    static func unique(_ names: [String]) -> [String] {
        var seen: Set<String> = []
        return names.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

/// The Teams Mac app, whose window is a web page. Each tile is an AXMenuItem titled
/// "Riya Sharma, muted, video is on, Context menu is available", the user's own starts with
/// "Myself video, ", and the tile of whoever talks holds an element with the class
/// `vdi-frame-occlusion` (the coloured outline). The wording is Teams' English one.
enum TeamsCallParser {
    static let speakingClass = "vdi-frame-occlusion"

    static func parse(_ windows: [CallNode]) -> CallSnapshot? {
        var snapshot = CallSnapshot()
        for window in windows {
            window.visit { node in
                let title = node.title.isEmpty ? node.label : node.title
                if let name = ownName(title) {
                    snapshot.me = name
                    snapshot.people.append(name)
                } else if node.role == "AXMenuItem", let name = remoteName(title) {
                    snapshot.people.append(name)
                    if node.contains({ $0.classes.contains(speakingClass) }) { snapshot.speaking.append(name) }
                }
            }
        }
        guard !snapshot.people.isEmpty else { return nil }
        snapshot.people = ZoomCallParser.unique(snapshot.people)
        snapshot.speaking = ZoomCallParser.unique(snapshot.speaking)
        snapshot.marksSpeakers = !snapshot.speaking.isEmpty
        return snapshot
    }

    /// "Sharma, Riya, muted, video is on, has context menu" → "Sharma, Riya", in any of Teams' languages.
    static func remoteName(_ title: String) -> String? {
        CallWords.cut(title, CallWords.teamsMenu).flatMap(clean)
    }

    /// "Myself video, Sneha Mishra, Unmuted, Has context menu" → "Sneha Mishra".
    static func ownName(_ title: String) -> String? {
        let parts = CallWords.parts(title)
        guard parts.count > 1, CallWords.teamsMine.contains(CallWords.normal(parts[0])) else { return nil }
        // "Bad network connection indicator" comes before the name.
        guard let first = parts.dropFirst().first(where: { !CallWords.teamsStates.contains(CallWords.normal($0)) }) else { return nil }
        return clean(CallWords.clean(String(title[first.startIndex...])))
    }

    private static func clean(_ text: String) -> String? {
        var name = text
        while let shorter = CallWords.cut(name, CallWords.teamsStates) ?? CallWords.cut(name, CallWords.teamsMenu) { name = shorter }
        while let (bare, tags) = CallWords.bracketed(name), CallWords.teamsTags.contains(tags.joined(separator: ", ")) { name = bare }
        return name.isEmpty || name.count > 80 ? nil : name
    }
}

/// Turns what the window shows, look by look, into the messages the extension would send
/// (`MeetTimeline.apply`). Pure, tested in `DesktopCallReaderTests`.
struct CallMessages {
    /// A window out of view for this long ends the call.
    static let goneAfter: TimeInterval = 20

    private(set) var source: CallSource?
    private(set) var marksSeen = false
    private var roster: CallSnapshot?
    private var speaking: Set<String> = []
    private var lastSeen: TimeInterval = 0

    mutating func next(_ seen: (source: CallSource, snapshot: CallSnapshot)?, at now: TimeInterval) -> [[String: Any]] {
        guard let (from, snapshot) = seen else {
            guard source != nil else { return [] }
            return now - lastSeen >= Self.goneAfter ? end(at: now) : hush(except: [], at: now)
        }
        var messages: [[String: Any]] = []
        if source != from {
            messages += end(at: now)
            source = from
            messages.append(["type": "meeting", "state": "joined", "app": from.rawValue, "at": now * 1000])
        }
        lastSeen = now
        if snapshot.marksSpeakers { marksSeen = true }
        let list = CallSnapshot(me: snapshot.me, people: snapshot.people, complete: snapshot.complete)
        if roster != list {
            roster = list
            var message: [String: Any] = ["type": "roster", "app": from.rawValue, "at": now * 1000, "complete": snapshot.complete,
                                          "people": snapshot.people.map { ["id": $0, "name": $0] }]
            if let me = snapshot.me { message["self"] = ["id": me, "name": me] }
            messages.append(message)
        }
        let talking = Set(snapshot.speaking.filter { $0 != snapshot.me })
        messages += hush(except: talking, at: now)
        for name in talking.subtracting(speaking).sorted() {
            messages.append(["type": "speaking", "id": name, "name": name, "on": true, "at": now * 1000])
        }
        speaking = talking
        return messages
    }

    mutating func end(at now: TimeInterval) -> [[String: Any]] {
        guard source != nil else { return [] }
        let messages = hush(except: [], at: now) + [["type": "meeting", "state": "left", "at": now * 1000]]
        self = CallMessages()
        return messages
    }

    private mutating func hush(except talking: Set<String>, at now: TimeInterval) -> [[String: Any]] {
        let quiet = speaking.subtracting(talking)
        speaking.subtract(quiet)
        return quiet.sorted().map { ["type": "speaking", "id": $0, "name": $0, "on": false, "at": now * 1000] }
    }
}

/// Reads who is in a Zoom or Teams call, and who is talking, from the apps' own windows, with the
/// Accessibility access AgentPanda already has for pasting. A browser extension can't see those apps.
/// Only while a meeting is being recorded; it clicks nothing, and keeps only names and when each
/// person talked. Chat and captions are never used.
@MainActor
final class DesktopCallReader {
    private let send: ([String: Any]) -> Void
    private var messages = CallMessages()
    private var task: Task<Void, Never>?

    init(send: @escaping ([String: Any]) -> Void) { self.send = send }

    func setRecording(_ recording: Bool) {
        task?.cancel()
        task = nil
        for message in messages.end(at: Date().timeIntervalSince1970) { send(message) }
        guard recording else {
            Task.detached(priority: .utility) { Self.exposeTeams(false) }
            return
        }
        task = Task { [weak self] in
            Self.exposeTeams(true)
            while !Task.isCancelled {
                guard let marksSeen = self?.messages.marksSeen else { return }
                let began = Date()
                let seen = await Task.detached(priority: .utility) { Self.look(marksSeen: marksSeen) }.value
                guard !Task.isCancelled, let self else { return }
                let before = self.messages.source
                for message in self.messages.next(seen, at: began.timeIntervalSince1970) { self.send(message) }
                if before != self.messages.source {
                    let source = self.messages.source?.rawValue ?? "none"
                    callLogger.notice("Call window: \(source, privacy: .public), \(seen?.snapshot.people.count ?? 0) people")
                }
                // Half a second between looks with a call on screen; now and then without one.
                // Never busy for more than a third of the time.
                let took = Date().timeIntervalSince(began)
                let wait = max(self.messages.source == nil ? 3 : 0.5, took * 2)
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
        }
    }

    // MARK: - The windows

    nonisolated private static let zoomID = "us.zoom.xos"
    nonisolated private static let teamsID = "com.microsoft.teams2"
    nonisolated private static let lookSeconds: TimeInterval = 1
    nonisolated private static let mostNodes = 8_000

    nonisolated private static func element(_ bundleID: String) -> AXUIElement? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first(where: { !$0.isTerminated }) else { return nil }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.5)
        return element
    }

    /// Teams, like other Chromium apps, describes its page only when asked to.
    nonisolated private static func exposeTeams(_ on: Bool) {
        guard AXIsProcessTrusted(), let teams = element(teamsID) else { return }
        AXUIElementSetAttributeValue(teams, "AXManualAccessibility" as CFString, on as CFBoolean)
    }

    nonisolated private static func look(marksSeen: Bool) -> (source: CallSource, snapshot: CallSnapshot)? {
        guard AXIsProcessTrusted() else { return nil }
        if let zoom = element(zoomID), let snapshot = ZoomCallParser.parse(windows(of: zoom), marksSeen: marksSeen) {
            return (.zoom, snapshot)
        }
        if let teams = element(teamsID) {
            exposeTeams(true) // it may have started after the recording
            if let snapshot = TeamsCallParser.parse(windows(of: teams)) { return (.teams, snapshot) }
        }
        return nil
    }

    nonisolated private static func windows(of app: AXUIElement) -> [CallNode] {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &raw) == .success,
              let windows = raw as? [AXUIElement] else { return [] }
        let deadline = Date().addingTimeInterval(lookSeconds)
        var left = mostNodes
        return windows.compactMap { node($0, depth: 0, left: &left, deadline: deadline) }
    }

    nonisolated private static let attributes = [
        kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, "AXDOMClassList", kAXChildrenAttribute,
    ] as CFArray

    nonisolated private static func node(_ element: AXUIElement, depth: Int, left: inout Int, deadline: Date) -> CallNode? {
        guard depth < 60, left > 0, Date() < deadline else { return nil }
        left -= 1
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, attributes, AXCopyMultipleAttributeOptions(), &raw) == .success,
              let values = raw as? [AnyObject], values.count == 6 else { return nil }
        var node = CallNode(role: values[0] as? String ?? "", title: values[1] as? String ?? "",
                            label: values[2] as? String ?? "", value: values[3] as? String ?? "",
                            classes: values[4] as? [String] ?? [])
        for child in values[5] as? [AXUIElement] ?? [] {
            if let child = self.node(child, depth: depth + 1, left: &left, deadline: deadline) { node.children.append(child) }
        }
        return node
    }
}
