import XCTest
@testable import VocalFlow

/// Home's "Coming up" days and the meetings list's day headings (Granola's layout).
final class ComingUpTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return c
    }()

    private func at(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    private func meeting(_ title: String, _ start: String, minutes: Double = 60) -> UpcomingMeeting {
        let begin = at(start)
        return UpcomingMeeting(id: title, title: title, start: begin, end: begin.addingTimeInterval(minutes * 60),
                               calendarTitle: "Work", calendarColor: nil, attendeeCount: 3, videoLink: nil)
    }

    func testTodayComesFirstEvenWhenNothingIsLeftThenDaysWithMeetings() {
        let now = at("2026-12-19T10:00:00Z") // 15:30 in India, Sat 19 Dec
        let days = ComingUp.days([
            meeting("Scrum Tue", "2026-12-22T03:30:00Z"),
            meeting("Done this morning", "2026-12-19T03:30:00Z"),   // ended: left out
            meeting("Scrum Mon", "2026-12-21T03:30:00Z"),
            meeting("Review Mon", "2026-12-21T09:30:00Z"),
        ], now: now, calendar: calendar)
        XCTAssertEqual(days.count, 3)
        XCTAssertTrue(days[0].meetings.isEmpty, "today, nothing left")
        XCTAssertEqual(calendar.component(.day, from: days[0].date), 19)
        XCTAssertEqual(days[1].meetings.map(\.title), ["Scrum Mon", "Review Mon"])
        XCTAssertEqual(days[2].meetings.map(\.title), ["Scrum Tue"])
    }

    func testDayTitles() {
        let now = at("2026-12-19T10:00:00Z")
        XCTAssertEqual(ComingUp.dayTitle(at("2026-12-19T02:00:00Z"), now: now, calendar: calendar), "Today")
        XCTAssertEqual(ComingUp.dayTitle(at("2026-12-18T12:00:00Z"), now: now, calendar: calendar), "Yesterday")
        XCTAssertEqual(ComingUp.dayTitle(at("2026-12-14T06:00:00Z"), now: now, calendar: calendar), "Mon 14 Dec")
        XCTAssertEqual(ComingUp.dayTitle(at("2025-08-31T06:00:00Z"), now: now, calendar: calendar), "Sun 31 Aug 2025")
    }

    func testWhoWasInAMeeting() {
        var note = Note.newLocal(title: "Sync")
        XCTAssertEqual(NoteRow.people(note, folderName: nil), "Me")
        note.participants = ["Mritunjoy Das"]
        XCTAssertEqual(NoteRow.people(note, folderName: "Work"), "Me, Mritunjoy Das · Work")
        note.participants = ["A", "B", "C", "D"]
        XCTAssertEqual(NoteRow.people(note, folderName: nil), "Me, A, B, +2")
    }

    /// 24-hour like Granola: the system's 12-hour clock without am/pm read 3 pm as "03:00".
    func testClockTimeIsTwentyFourHour() {
        let afternoon = Calendar.current.date(bySettingHour: 15, minute: 7, second: 0, of: Date())!
        XCTAssertEqual(afternoon.clockTime, "15:07")
        let morning = Calendar.current.date(bySettingHour: 9, minute: 5, second: 0, of: Date())!
        XCTAssertEqual(morning.clockTime, "09:05")
    }
}
