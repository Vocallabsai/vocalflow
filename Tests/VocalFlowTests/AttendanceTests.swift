import XCTest
@testable import VocalFlow

/// Who came to a call and when, from the lists the call showed.
final class AttendanceTests: XCTestCase {
    private var timeline = MeetTimeline()

    private func joined(_ at: Double, app: String = "zoom", code: String = "1") {
        timeline.apply(["type": "meeting", "state": "joined", "app": app, "code": code, "at": at * 1000])
    }
    private func left(_ at: Double) { timeline.apply(["type": "meeting", "state": "left", "at": at * 1000]) }
    private func roster(_ names: [String], _ at: Double, app: String = "zoom", complete: Bool = true, counted: Bool? = nil) {
        var message: [String: Any] = ["type": "roster", "app": app, "at": at * 1000, "complete": complete,
                                      "self": ["id": "Sneha", "name": "Sneha"],
                                      "people": (["Sneha"] + names).map { ["id": $0, "name": $0] }]
        if let counted { message["counted"] = counted }
        timeline.apply(message)
    }
    /// "Riya 1000-1300 left"
    private func list(_ from: Double, _ to: Double) -> [String] {
        timeline.attendance(from: from, to: to, user: "sneha").map { person in
            person.name + person.stays.map { " \(Int($0.start.timeIntervalSince1970))-\(Int($0.end.timeIntervalSince1970)) \($0.ending.rawValue)" }.joined()
        }
    }

    func testComingAndGoing() {
        joined(1000); roster(["Riya"], 1000); roster(["Riya", "Aman"], 1200); roster(["Aman"], 1300)
        XCTAssertEqual(list(1000, 1500), ["Sneha 1000-1500 stayed", "Riya 1000-1300 left", "Aman 1200-1500 stayed"])
        roster(["Aman", "Riya"], 1400)
        XCTAssertEqual(list(1000, 1500)[1], "Riya 1000-1300 left 1400-1500 stayed")
    }

    func testAShortDropIsOneStay() {
        joined(1000); roster(["Riya"], 1000); roster([], 1100); roster(["Riya"], 1130)
        XCTAssertEqual(list(1000, 1200)[1], "Riya 1000-1200 stayed")
    }

    func testOutOfViewIsNotLeaving() {
        joined(1000); roster(["Riya", "Aman"], 1000); roster(["Aman"], 1100, complete: false)
        XCTAssertEqual(list(1000, 1500)[2], "Riya 1000-1100 last_seen")
        roster(["Aman", "Riya"], 1400, complete: false)
        XCTAssertEqual(list(1000, 1500)[2], "Riya 1000-1500 stayed", "scrolled back into view")
    }

    /// Meet's `complete` is always true, so only its own count (`counted`) can say someone left.
    func testMeetNeedsItsCount() {
        joined(1000, app: "meet"); roster(["Riya"], 1000, app: "meet"); roster([], 1100, app: "meet")
        XCTAssertEqual(list(1000, 1500)[1], "Riya 1000-1100 last_seen")
        roster([], 1130, app: "meet", counted: true)
        XCTAssertEqual(list(1000, 1500)[1], "Riya 1000-1100 left")
    }

    func testEachCallHasItsOwnPeople() {
        joined(1000); roster(["Riya"], 1000); left(1300)
        joined(1400); roster(["Riya"], 1400)
        XCTAssertEqual(list(1000, 1500)[1], "Riya 1000-1500 stayed", "a reload of the same call goes on")
        left(1500)
        joined(1600, code: "2"); roster(["Riya", "Aman"], 1600)
        XCTAssertEqual(list(1590, 1700), ["Sneha 1600-1700 stayed", "Aman 1600-1700 stayed", "Riya 1600-1700 stayed"])
    }

    func testBeforeAndAfterTheRecordingIsLeftOut() {
        joined(1000); roster(["Early", "Riya"], 1000); roster(["Riya"], 1100)
        roster(["Riya", "Late"], 2100)
        XCTAssertEqual(list(1200, 2000), ["Sneha 1000-2000 stayed", "Riya 1000-2000 stayed"])
    }

    func testRecordingAgainAddsToTheList() {
        joined(1000); roster(["Riya"], 1000)
        let first = timeline.attendance(from: 1000, to: 1200, user: "Sneha")
        roster(["Riya", "Aman"], 1300)
        let both = Attendee.merge(first, timeline.attendance(from: 1250, to: 1400, user: "Sneha"))
        XCTAssertEqual(both.map(\.name), ["Sneha", "Riya", "Aman"])
        XCTAssertEqual(both.map(\.stays.count), [1, 1, 1])
        XCTAssertEqual(both[1].stays[0].end, Date(timeIntervalSince1970: 1400))
    }

    /// The Mac apps, through the same messages `DesktopCallReader` sends.
    func testZoomAndTeamsApps() {
        for (app, complete, ending) in [(CallSource.zoom, true, "left"), (.teams, false, "last_seen")] {
            timeline = MeetTimeline()
            var messages = CallMessages()
            func look(_ people: [String], _ at: Double) {
                let snapshot = CallSnapshot(me: "Sneha", people: ["Sneha"] + people, complete: complete)
                for message in messages.next((app, snapshot), at: at) { XCTAssertTrue(timeline.apply(message)) }
            }
            look(["Riya"], 1000); look(["Riya", "Aman"], 1200); look(["Aman"], 1300)
            XCTAssertEqual(list(995, 1500), ["Sneha 1000-1500 stayed", "Riya 1000-1300 \(ending)", "Aman 1200-1500 stayed"], app.name)
        }
    }

    /// Without a meeting code, a call some minutes later is another call.
    func testTheNextCallWithoutACodeStartsAfresh() {
        for start in [1000.0, 1400] {
            timeline.apply(["type": "meeting", "state": "joined", "app": "teams", "at": start * 1000])
            roster(["Riya"], start, app: "teams", complete: false)
            left(start + 200)
        }
        XCTAssertEqual(list(1395, 1600), ["Sneha 1400-1600 stayed", "Riya 1400-1600 stayed"])
    }

    func testSavedWithTheNoteAndCopied() throws {
        joined(1000); roster(["Riya"], 1000); roster([], 1100, complete: false)
        var note = Note.newLocal()
        note.attendance = timeline.attendance(from: 1000, to: 1200, user: "Sneha")
        let back = try JSONDecoder().decode(Note.self, from: JSONEncoder().encode(note))
        XCTAssertEqual(back.attendance, note.attendance)
        let lines = AttendanceList.table(note.attendance ?? []).components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[2].hasPrefix("Riya\t") && lines[2].contains("last seen"), lines[2])
    }
}
