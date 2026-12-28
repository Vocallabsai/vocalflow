import XCTest
@testable import VocalFlow

/// The local link to the browser extension: who may connect, and what its messages add up to.
@MainActor
final class MeetExtensionBridgeTests: XCTestCase {
    private let extensionOrigin = "chrome-extension://jegnofpmgnfllifpdpkhcokaopeocpbb"

    // MARK: - Server

    private func startBridge() async throws -> (MeetExtensionBridge, UInt16) {
        let bridge = MeetExtensionBridge(port: 0)
        bridge.start()
        let deadline = Date().addingTimeInterval(5)
        while bridge.port == nil && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        let port = try XCTUnwrap(bridge.port, "the server never started")
        return (bridge, port)
    }

    private func socket(port: UInt16, origin: String?) -> URLSessionWebSocketTask {
        var request = URLRequest(url: URL(string: "ws://127.0.0.1:\(port)")!)
        if let origin { request.setValue(origin, forHTTPHeaderField: "Origin") }
        let task = URLSession.shared.webSocketTask(with: request)
        task.resume()
        return task
    }

    private func waitUntil(_ condition: @MainActor () -> Bool, timeout: TimeInterval = 5) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
    }

    func testTheExtensionIsWelcomedAndHeard() async throws {
        let (bridge, port) = try await startBridge()
        defer { bridge.stop() }
        let task = socket(port: port, origin: extensionOrigin)
        defer { task.cancel(with: .goingAway, reason: nil) }

        try await task.send(.string(#"{"type":"hello","v":1,"version":"0.1.0"}"#))
        guard case .string(let welcome) = try await task.receive() else { return XCTFail("expected text") }
        XCTAssertTrue(welcome.contains("\"welcome\""), welcome)
        XCTAssertTrue(welcome.contains("\"recording\":false"), welcome)
        try await task.send(.string(#"{"type":"roster","at":1000000,"self":{"id":"me","name":"Sneha"},"people":[{"id":"me","name":"Sneha (You)"},{"id":"p2","name":"Riya"}]}"#))
        await waitUntil { bridge.extensionVersion != nil && bridge.participantCount == 1 }
        XCTAssertEqual(bridge.extensionVersion, "0.1.0")
        XCTAssertEqual(bridge.participantCount, 1, "the user isn't counted")
        XCTAssertTrue(bridge.isConnected)

        bridge.setRecording(true)
        guard case .string(let status) = try await task.receive() else { return XCTFail("expected text") }
        XCTAssertTrue(status.contains("\"recording\":true"), status)
    }

    /// Chrome quit, or the extension reloaded, in the middle of a call.
    func testACallEndsWhenTheBrowserGoesAway() async throws {
        let bridge = MeetExtensionBridge(port: 0, callGoneSeconds: 0.4)
        bridge.start()
        defer { bridge.stop() }
        await waitUntil { bridge.port != nil }
        let port = try XCTUnwrap(bridge.port)
        func join() async throws -> URLSessionWebSocketTask {
            let task = socket(port: port, origin: extensionOrigin)
            try await task.send(.string(#"{"type":"hello","v":1,"version":"0.2.0"}"#))
            try await task.send(.string(#"{"type":"meeting","state":"joined","app":"zoom","code":"1","at":1000000}"#))
            await waitUntil { bridge.isConnected && bridge.inMeeting }
            return task
        }
        let first = try await join()
        XCTAssertTrue(bridge.inMeeting)
        first.cancel(with: .goingAway, reason: nil)
        await waitUntil { !bridge.isConnected }
        let second = try await join()
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertTrue(bridge.inMeeting, "the page came straight back")
        second.cancel(with: .goingAway, reason: nil)
        await waitUntil { !bridge.inMeeting }
        XCTAssertFalse(bridge.inMeeting)
    }

    /// A web page's WebSocket carries the page's own origin, so a site can't reach AgentPanda.
    func testAWebsiteIsRefused() async throws {
        let (bridge, port) = try await startBridge()
        defer { bridge.stop() }
        for origin in ["https://evil.example", "chrome-extension://someotherextensionid", nil] {
            let task = socket(port: port, origin: origin)
            try? await task.send(.string(#"{"type":"hello","v":1,"version":"6.6.6"}"#))
            let started = Date()
            do {
                _ = try await task.receive()
                XCTFail("\(origin ?? "no origin") was let in")
            } catch {
                // Refused: the server closes the socket instead of letting it hang.
                XCTAssertLessThan(Date().timeIntervalSince(started), 10, "\(origin ?? "no origin") hung")
            }
            XCTAssertEqual(bridge.connectionCount, 0)
            task.cancel()
        }
        XCTAssertNil(bridge.extensionVersion)
    }

    // MARK: - Timeline

    private func apply(_ timeline: inout MeetTimeline, _ json: String) {
        let object = try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
        XCTAssertTrue(timeline.apply(object), json)
    }

    func testSpeakingBecomesSpansWithoutTheUser() {
        var t = MeetTimeline()
        apply(&t, #"{"type":"meeting","state":"joined","code":"abc-defg-hij","title":"Weekly sync","at":1000000}"#)
        apply(&t, #"{"type":"roster","at":1000000,"self":{"id":"me","name":"Sneha"},"people":[{"id":"p2","name":"Riya"},{"id":"p3","name":"Aman"}]}"#)
        apply(&t, #"{"type":"speaking","at":1001000,"id":"p2","name":"Riya","on":true}"#)
        apply(&t, #"{"type":"speaking","at":1004000,"id":"p2","name":"Riya","on":false}"#)
        apply(&t, #"{"type":"speaking","at":1002000,"id":"me","name":"Sneha","on":true}"#)
        apply(&t, #"{"type":"speaking","at":1003000,"id":"me","name":"Sneha","on":false}"#)
        apply(&t, #"{"type":"speaking","at":1005000,"id":"p3","name":"Aman","on":true}"#)

        let spans = t.speakingSpans(from: 1000, to: 1010, now: 1006)
        XCTAssertEqual(spans, [SpeakerNamer.Span(name: "Riya", start: 1001, end: 1004),
                               SpeakerNamer.Span(name: "Aman", start: 1005, end: 1006)])
        XCTAssertEqual(t.remoteNames(from: 1000, to: 1010), ["Aman", "Riya"])
        XCTAssertEqual(t.meetingTitle, "Weekly sync")
        XCTAssertTrue(t.inMeeting)

        // Leaving closes Aman's span.
        apply(&t, #"{"type":"meeting","state":"left","at":1007000}"#)
        XCTAssertFalse(t.inMeeting)
        XCTAssertEqual(t.speakingSpans(from: 1000, to: 1010, now: 1009).last,
                       SpeakerNamer.Span(name: "Aman", start: 1005, end: 1007))
    }

    /// The user's own tile (doubled by extension 0.1.0, in another case than the account name)
    /// is still the user: not a remote name, and their speaking isn't a span.
    func testTheUserIsRecognisedDespiteADoubledNameInAnotherCase() {
        var t = MeetTimeline()
        apply(&t, #"{"type":"meeting","state":"joined","code":"abc-defg-hij","at":1000000}"#)
        apply(&t, #"{"type":"roster","at":1000000,"self":{"id":"","name":"Sneha Mishra"},"people":[{"id":"p1","name":"SNEHA MISHRASNEHA MISHRA"},{"id":"p2","name":"KRISH KUMARKRISH KUMAR"}]}"#)
        apply(&t, #"{"type":"speaking","at":1001000,"id":"p1","on":true}"#)
        apply(&t, #"{"type":"speaking","at":1002000,"id":"p1","on":false}"#)
        XCTAssertEqual(t.me?.name, "Sneha Mishra")
        XCTAssertEqual(t.remoteNames(from: 1000, to: 1010), ["KRISH KUMAR"])
        XCTAssertEqual(t.speakingSpans(from: 1000, to: 1010, now: 1005), [])
    }

    /// Names come from speaker timing only (the mentor's rule, 2026-12-19). Extension 0.1.2 and
    /// older still send Meet's captions: they're accepted, so the link stays healthy, but dropped.
    func testCaptionsFromOldExtensionsAreDropped() {
        var t = MeetTimeline()
        apply(&t, #"{"type":"roster","at":1000000,"self":{"id":"me","name":"Sneha"},"people":[{"id":"p2","name":"Riya"},{"id":"p3","name":"Aman"}]}"#)
        apply(&t, #"{"type":"caption","at":1003000,"name":"Riya","text":"Friday works.","start":1001000,"end":1003000}"#)
        XCTAssertEqual(t.speakingSpans(from: 1000, to: 1010, now: 1005), [])
        XCTAssertEqual(t.remoteNames(from: 1000, to: 1010), ["Aman", "Riya"])
    }

    /// The last list came before the recording (the Meet tab was hidden after it): the people on it
    /// still count while the call is on, and until the moment it ends.
    func testPeopleOnTheLastListCountUntilTheCallEnds() {
        var t = MeetTimeline()
        apply(&t, #"{"type":"meeting","state":"joined","code":"abc-defg-hij","at":1000000}"#)
        apply(&t, #"{"type":"roster","at":1000000,"self":{"id":"me","name":"Sneha"},"people":[{"id":"p2","name":"Navjot Kumar Singh"}]}"#)
        XCTAssertEqual(t.remoteNames(from: 1200, to: 1300), ["Navjot Kumar Singh"], "no newer list while the tab was hidden")
        apply(&t, #"{"type":"meeting","state":"left","at":1250000}"#)
        XCTAssertEqual(t.remoteNames(from: 1200, to: 1300), ["Navjot Kumar Singh"], "there until the call ended")
        XCTAssertEqual(t.remoteNames(from: 1400, to: 1500), [], "not after it")
    }

    func testOldHistoryIsForgotten() {
        var t = MeetTimeline()
        apply(&t, #"{"type":"speaking","at":1000000,"id":"p2","name":"Riya","on":true}"#)
        apply(&t, #"{"type":"speaking","at":1002000,"id":"p2","name":"Riya","on":false}"#)
        t.prune(before: 1005)
        XCTAssertTrue(t.speakingSpans(from: 0, to: 2000, now: 2000).isEmpty)
    }

    /// The popup's button: only "start" and "stop" reach the app.
    func testThePopupCanOnlyStartOrStopNotes() {
        let bridge = MeetExtensionBridge(port: 0)
        var asked: [String] = []
        bridge.onCommand = { asked.append($0) }
        bridge.handle(["type": "command", "action": "start"])
        bridge.handle(["type": "command", "action": "stop"])
        bridge.handle(["type": "command", "action": "delete-all-notes"])
        bridge.handle(["type": "command"])
        XCTAssertEqual(asked, ["start", "stop"])
    }

    /// A Meet call starting is announced once, not again with every list of people.
    func testAMeetCallStartingIsAnnouncedOnce() {
        let bridge = MeetExtensionBridge(port: 0)
        var joins: [String?] = []
        bridge.onMeetingJoined = { code, _, _ in joins.append(code) }
        bridge.handle(["type": "meeting", "state": "joined", "code": "abc-defg-hij", "title": "Weekly sync", "at": 1_000_000.0])
        bridge.handle(["type": "roster", "at": 1_000_500.0, "people": [["id": "p2", "name": "Riya"]]])
        bridge.handle(["type": "roster", "at": 1_002_500.0, "people": [["id": "p2", "name": "Riya"]]])
        XCTAssertEqual(joins, ["abc-defg-hij"])
        bridge.handle(["type": "meeting", "state": "left", "at": 1_010_000.0])
        bridge.handle(["type": "meeting", "state": "joined", "code": "xyz-abcd-efg", "at": 1_020_000.0])
        XCTAssertEqual(joins, ["abc-defg-hij", "xyz-abcd-efg"])
    }

    /// Both copies of the extension may connect: the unpacked one and the Chrome Web Store one.
    func testTheStoreCopyOfTheExtensionIsAllowed() {
        XCTAssertTrue(MeetExtensionBridge.extensionOrigins.contains("chrome-extension://jegnofpmgnfllifpdpkhcokaopeocpbb"))
        XCTAssertTrue(MeetExtensionBridge.extensionOrigins.contains("chrome-extension://bmggdmojkdnlndlfmjafmjhbbplmlnlo"))
        for origin in MeetExtensionBridge.extensionOrigins {
            let id = origin.replacingOccurrences(of: "chrome-extension://", with: "")
            XCTAssertEqual(id.count, 32, origin)
            XCTAssertTrue(id.allSatisfy { ("a"..."p").contains($0) }, "Chrome ids use only a–p: \(origin)")
        }
    }

    func testUnknownMessagesAreIgnored() {
        var t = MeetTimeline()
        XCTAssertFalse(t.apply(["type": "something-new"]))
        XCTAssertFalse(t.apply(["no": "type"]))
    }
}
