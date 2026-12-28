import XCTest
@testable import VocalFlow

/// Made-up windows with the labels Zoom and Teams give their tiles.
final class DesktopCallReaderTests: XCTestCase {
    private func tile(_ label: String) -> CallNode { CallNode(role: "AXTabGroup", label: label) }
    private func text(_ value: String) -> CallNode { CallNode(role: "AXStaticText", value: value) }
    private func button(_ label: String) -> CallNode { CallNode(role: "AXButton", label: label) }
    private func window(_ children: [CallNode]) -> CallNode {
        CallNode(role: "AXWindow", title: "Zoom Meeting", children: [CallNode(role: "AXGroup", children: children)])
    }

    // MARK: - Zoom

    func testZoomTiles() {
        XCTAssertEqual(ZoomCallParser.tile("Riya Sharma, Computer audio unmuted, Video on, active speaker"),
                       .init(name: "Riya Sharma", micOn: true, isSpeaking: true))
        XCTAssertEqual(ZoomCallParser.tile("Sharma, Riya, Computer audio muted, Video off"),
                       .init(name: "Sharma, Riya", micOn: false, isSpeaking: false), "a comma in the name")
        XCTAssertEqual(ZoomCallParser.tile("Aman, Phone audio unmuted")?.micOn, true)
        XCTAssertEqual(ZoomCallParser.tile("Aman, No audio connected")?.name, "Aman")
        XCTAssertNil(ZoomCallParser.tile("grid view"))
        XCTAssertNil(ZoomCallParser.tile("Riya, computer audio is what we discussed"))
    }

    func testZoomRows() {
        XCTAssertEqual(ZoomCallParser.row("Sneha Mishra (Host, me)")?.name, "Sneha Mishra")
        XCTAssertEqual(ZoomCallParser.row("Sneha Mishra (Host, me)")?.isMe, true)
        XCTAssertEqual(ZoomCallParser.row("Anna (EU)")?.name, "Anna (EU)", "part of the name")
        XCTAssertEqual(ZoomCallParser.row("Aman (Co-host)")?.isMe, false)
    }

    /// Labels as Zoom for Mac 7.3.0's own translations write them.
    func testZoomInOtherLanguages() throws {
        XCTAssertEqual(ZoomCallParser.tile("Sharma, Riya, Bei Computeraudio Stummschaltung deaktiviert, Video an, active speaker"),
                       .init(name: "Sharma, Riya", micOn: true, isSpeaking: true))
        XCTAssertEqual(ZoomCallParser.tile("Riya, ミュートされたコンピュータ オーディオ, ビデオをオンにする"), .init(name: "Riya", micOn: false, isSpeaking: false))
        XCTAssertEqual(ZoomCallParser.tile("Aman, Telephone unmuted"), .init(name: "Aman", micOn: true, isSpeaking: false), "how it words a phone")
        for tag in ["(Ich)", "(Host, Ich)", "(anfitrión, yo)", "(ホスト, 自分)", "（主持人，我）"] {
            let row = ZoomCallParser.row("Sneha Mishra \(tag)")
            XCTAssertEqual(row?.name, "Sneha Mishra", tag)
            XCTAssertEqual(row?.isMe, true, tag)
        }
        XCTAssertEqual(ZoomCallParser.talker("正在发言：Riya Sharma"), "Riya Sharma")
        XCTAssertEqual(ZoomCallParser.talker("la parole est à\u{a0}: Riya"), "Riya")
        XCTAssertNil(ZoomCallParser.talker("Note: Riya"))
        XCTAssertEqual(ZoomCallParser.accountName("Zoom, Mishra, Sneha, In einem Zoom Meeting, Pro"), "Mishra, Sneha")

        let call = window([
            tile("Riya, Audio de la computadora no silenciado, Vídeo activado"), tile("Sneha, Audio de la computadora silenciado, Vídeo desactivado"),
            CallNode(role: "AXOutline", label: "Lista de participantes", children: [text("Sneha (anfitrión, yo)"), text("Riya")]),
            button("Close participants panel, opened, 2 participants, 1 person is waiting"),
        ])
        let seen = try XCTUnwrap(ZoomCallParser.parse([call]))
        XCTAssertEqual(seen.me, "Sneha")
        XCTAssertEqual(seen.people, ["Sneha", "Riya"])
        XCTAssertTrue(seen.complete)
    }

    func testTeamsInOtherLanguages() {
        XCTAssertEqual(TeamsCallParser.remoteName("Sharma, Riya (Gast), stummgeschaltet, Video ist ein, weist Kontextmenü auf"), "Sharma, Riya")
        XCTAssertEqual(TeamsCallParser.remoteName("रिया, म्यूट किया गया, वीडियो जारी है, इसमें प्रसंग मेनू है"), "रिया")
        XCTAssertEqual(TeamsCallParser.ownName("Video von mir selbst, Sneha Mishra, weist Kontextmenü auf"), "Sneha Mishra")
        XCTAssertNil(TeamsCallParser.remoteName("Weitere Optionen"))
        XCTAssertNil(TeamsCallParser.ownName("Sneha, Riya"))
    }

    func testZoomCall() throws {
        let call = window([
            tile("Riya Sharma, Computer audio unmuted, active speaker"),
            tile("Riya Sharma, Computer audio unmuted, Video on, active speaker"),
            tile("Sneha Mishra, Computer audio muted, Video on"),
            tile("Aman, Computer audio muted, Video off"),
            CallNode(role: "AXOutline", label: "Participants list",
                     children: [text("Sneha Mishra (me)"), text("Riya Sharma (Host)"), text("Aman")]),
            text("Participants (3)"),
        ])
        let seen = try XCTUnwrap(ZoomCallParser.parse([call]))
        XCTAssertEqual(seen.me, "Sneha Mishra")
        XCTAssertEqual(Set(seen.people), ["Sneha Mishra", "Riya Sharma", "Aman"])
        XCTAssertEqual(seen.speaking, ["Riya Sharma"])
        XCTAssertTrue(seen.complete)
    }

    func testZoomHomeWindowIsNoCall() {
        XCTAssertNil(ZoomCallParser.parse([window([button("Zoom, Sneha Mishra, Available, Pro account"), text("Home")])]))
        XCTAssertNil(ZoomCallParser.parse([]))
    }

    func testZoomPeopleOffScreenAreNoticed() throws {
        let seen = try XCTUnwrap(ZoomCallParser.parse([window([
            tile("Riya Sharma, Computer audio unmuted"), button("Open participants panel, closed, 5 participants"),
        ])]))
        XCTAssertFalse(seen.complete)
        XCTAssertEqual(seen.speaking, [], "someone off screen may be talking")
    }

    func testZoomSharingWindowSaysWhoTalks() throws {
        XCTAssertEqual(try XCTUnwrap(ZoomCallParser.parse([window([text("Talking: Riya Sharma")])])).speaking, ["Riya Sharma"])
    }

    func testZoomWithoutMarksUsesTheOnlyOpenMic() throws {
        let call = window([
            tile("Riya Sharma, Computer audio unmuted"), tile("Aman, Computer audio muted"),
            tile("Sneha Mishra, Computer audio unmuted"), button("Zoom, Sneha Mishra, In a Zoom Meeting, Pro account"),
            button("Open participants panel, closed, 3 participants"),
        ])
        XCTAssertEqual(try XCTUnwrap(ZoomCallParser.parse([call])).speaking, ["Riya Sharma"])
        XCTAssertEqual(try XCTUnwrap(ZoomCallParser.parse([call], marksSeen: true)).speaking, [], "unmarked means silence")
    }

    // MARK: - Teams

    func testTeamsCall() throws {
        let outline = CallNode(role: "AXGroup", classes: ["abc", "vdi-frame-occlusion"])
        let call = CallNode(role: "AXWindow", children: [
            CallNode(role: "AXMenuItem", title: "Sharma, Riya (Guest), video is on, Context menu is available",
                     children: [CallNode(role: "AXGroup", children: [outline])]),
            CallNode(role: "AXMenuItem", title: "Aman, muted, Context menu is available"),
            CallNode(role: "AXMenuItem", title: "Myself video, Sneha Mishra, Unmuted, Has context menu", children: [outline]),
        ])
        let seen = try XCTUnwrap(TeamsCallParser.parse([call]))
        XCTAssertEqual(seen.me, "Sneha Mishra")
        XCTAssertEqual(seen.people, ["Sharma, Riya", "Aman", "Sneha Mishra"])
        XCTAssertEqual(seen.speaking, ["Sharma, Riya"])
        XCTAssertNil(TeamsCallParser.parse([CallNode(role: "AXWindow", children: [CallNode(role: "AXMenuItem", title: "Reply")])]))
    }

    // MARK: - Messages into the timeline

    func testMessagesNameAGroupCall() {
        var messages = CallMessages(), timeline = MeetTimeline()
        func look(_ speaking: [String], at now: TimeInterval) {
            let snapshot = CallSnapshot(me: "Sneha", people: ["Sneha", "Riya", "Aman"], speaking: speaking, complete: true)
            for message in messages.next((.zoom, snapshot), at: now) { XCTAssertTrue(timeline.apply(message)) }
        }
        look(["Riya"], at: 1000)
        look(["Riya"], at: 1004)
        look(["Aman", "Sneha"], at: 1005)
        for message in messages.next(nil, at: 1010) { timeline.apply(message) }
        XCTAssertTrue(timeline.inMeeting, "a hidden window isn't the end of the call")
        XCTAssertEqual(timeline.source, .zoom)
        XCTAssertEqual(timeline.me?.name, "Sneha")
        XCTAssertEqual(timeline.speakingSpans(from: 990, to: 1020, now: 1020),
                       [.init(name: "Riya", start: 1000, end: 1005), .init(name: "Aman", start: 1005, end: 1010)])
        XCTAssertEqual(timeline.remoteNames(from: 995, to: 1010), ["Aman", "Riya"])
        for message in messages.next(nil, at: 1040) { timeline.apply(message) }
        XCTAssertFalse(timeline.inMeeting)
    }

    func testOneNameOfManyIsNotAOneToOneCall() {
        var timeline = MeetTimeline()
        func roster(_ complete: Bool, at: Double) {
            timeline.apply(["type": "roster", "app": "zoom", "at": at * 1000, "complete": complete, "people": [["id": "r", "name": "Riya"]]])
        }
        timeline.apply(["type": "meeting", "state": "joined", "app": "zoom", "at": 1_000_000.0])
        roster(false, at: 1000); roster(true, at: 1003)
        XCTAssertTrue(timeline.listsEveryone, "someone joining")
        roster(false, at: 1010); XCTAssertFalse(timeline.listsEveryone)
        roster(true, at: 1100); XCTAssertFalse(timeline.listsEveryone, "someone unseen was there for a while")
        let line = SpeakerNamer.Line(id: UUID(), voice: "1:0", start: 1010, end: 1012, text: "hello")
        XCTAssertEqual(SpeakerNamer.names(for: [line], spans: [], remoteNames: ["Riya"], listsEveryone: false), [:])
        XCTAssertEqual(SpeakerNamer.names(for: [line], spans: [], remoteNames: ["Riya"]).count, 1)
    }

    @MainActor
    func testDesktopCallAndExtensionDontMix() {
        let bridge = MeetExtensionBridge(port: 0)
        var offered = 0
        bridge.onMeetingJoined = { _, _, _ in offered += 1 }
        bridge.handleDesktop(["type": "meeting", "state": "joined", "app": "teams", "at": 1000.0])
        XCTAssertTrue(bridge.hasCall)
        XCTAssertEqual(bridge.source, .teams)
        bridge.handle(["type": "meeting", "state": "joined", "code": "abc-defg-hij", "at": 2000.0])
        XCTAssertEqual(bridge.source, .teams, "the browser's call waits")
        bridge.handleDesktop(["type": "meeting", "state": "left", "at": 3000.0])
        XCTAssertFalse(bridge.hasCall)
        XCTAssertEqual(offered, 0, "already recording")
        bridge.handle(["type": "meeting", "state": "joined", "app": "zoom", "at": 4000.0])
        XCTAssertEqual(offered, 1)
        XCTAssertEqual(bridge.source, .zoom)
    }
}
