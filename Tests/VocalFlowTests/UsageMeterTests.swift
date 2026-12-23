import XCTest
@testable import VocalFlow

/// The sidebar's "of 12h today" meter: counted like the server's daily cap (per stream, per day
/// in India time) and full once the server says the day is used up.
@MainActor
final class UsageMeterTests: XCTestCase {
    private var meter: UsageMeter!

    override func setUp() async throws {
        let defaults = UserDefaults(suiteName: "UsageMeterTests-\(UUID().uuidString)")!
        meter = UsageMeter(defaults: defaults)
    }

    private func at(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    func testTheDayTurnsOverAtMidnightInIndia() {
        XCTAssertEqual(UsageMeter.indiaDay(at("2026-12-16T18:29:59Z")), "2026-12-16")
        XCTAssertEqual(UsageMeter.indiaDay(at("2026-12-16T18:30:00Z")), "2026-12-17")
    }

    func testAMeetingCountsEachStreamAndARunningOneCountsSoFar() {
        let start = at("2026-12-16T05:00:00Z") // 10:30 in India
        let token = meter.begin(streams: 2, now: start)
        // Half an hour in, two streams: an hour of the day's time.
        XCTAssertEqual(meter.usedToday(now: start.addingTimeInterval(1800)), 3600)
        meter.end(token, now: start.addingTimeInterval(3600))
        meter.add(90, endedAt: start.addingTimeInterval(4000)) // a dictation
        XCTAssertEqual(meter.usedToday(now: start.addingTimeInterval(5000)), 2 * 3600 + 90)
        XCTAssertEqual(meter.summary(now: start.addingTimeInterval(5000)), "2h 1m of 12h today")
        // The next day in India starts empty.
        XCTAssertEqual(meter.usedToday(now: at("2026-12-16T18:31:00Z")), 0)
    }

    func testTheServerSayingUsedUpFillsTheMeterForThatDayOnly() {
        let now = at("2026-12-16T10:00:00Z")
        meter.add(600, endedAt: now)
        meter.markUsedUp(now: now)
        XCTAssertEqual(meter.usedToday(now: now), UsageMeter.dailyLimit)
        XCTAssertEqual(meter.summary(now: now), "Today's limit used up")
        XCTAssertEqual(meter.usedToday(now: at("2026-12-16T19:00:00Z")), 0, "a new day in India")
    }

    func testThePlansLimitIsWhatTheMeterCountsAgainst() {
        let now = at("2026-12-16T10:00:00Z")
        meter.add(7200, endedAt: now)
        meter.limit = 16 * 3600 // Business
        XCTAssertEqual(meter.summary(now: now), "2h of 16h today")
        meter.limit = nil // Enterprise: no cap
        XCTAssertEqual(meter.summary(now: now), "2h today")
        meter.markUsedUp(now: now)
        XCTAssertEqual(meter.usedToday(now: now), 7200, "with no cap, used up means nothing")
        meter.limit = UsageMeter.dailyLimit
        XCTAssertEqual(meter.usedToday(now: now), UsageMeter.dailyLimit)
    }

    func testDurations() {
        XCTAssertEqual(UsageMeter.duration(0), "0m")
        XCTAssertEqual(UsageMeter.duration(45 * 60 + 59), "45m")
        XCTAssertEqual(UsageMeter.duration(2 * 3600), "2h")
        XCTAssertEqual(UsageMeter.duration(80 * 60), "1h 20m")
    }
}
