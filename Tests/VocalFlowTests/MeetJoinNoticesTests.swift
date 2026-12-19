import XCTest
@testable import VocalFlow

/// "Take notes?" for a Google Meet call the extension reported: once per meeting, and not on top of
/// the microphone notice for the same call.
final class MeetJoinNoticesTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    func testOncePerMeeting() {
        var notices = MeetJoinNotices()
        XCTAssertTrue(notices.shouldShow(code: "abc-defg-hij", at: start))
        XCTAssertFalse(notices.shouldShow(code: "abc-defg-hij", at: start.addingTimeInterval(60)),
                       "the same call reported again after a reload")
        XCTAssertTrue(notices.shouldShow(code: "xyz-abcd-efg", at: start.addingTimeInterval(120)), "another call")
        XCTAssertTrue(notices.shouldShow(code: "abc-defg-hij", at: start.addingTimeInterval(31 * 60)),
                      "the same room much later is a new meeting")
    }

    func testACallWithoutACodeWaitsFiveMinutes() {
        var notices = MeetJoinNotices()
        XCTAssertTrue(notices.shouldShow(code: nil, at: start))
        XCTAssertFalse(notices.shouldShow(code: nil, at: start.addingTimeInterval(4 * 60)))
        XCTAssertTrue(notices.shouldShow(code: nil, at: start.addingTimeInterval(6 * 60)))
    }

    func testTheMicrophoneNoticeStaysQuietAfterAMeetOne() {
        var notices = MeetJoinNotices()
        XCTAssertFalse(notices.recentlyShown(at: start))
        _ = notices.shouldShow(code: "abc-defg-hij", at: start)
        XCTAssertTrue(notices.recentlyShown(at: start.addingTimeInterval(30)))
        XCTAssertFalse(notices.recentlyShown(at: start.addingTimeInterval(3 * 60)))
    }

    func testAMeetNoticeRightAfterTheMicrophoneOneIsQuiet() {
        var notices = MeetJoinNotices()
        notices.micNoticeShown(at: start)
        XCTAssertTrue(notices.micNoticeRecently(at: start.addingTimeInterval(10)), "it replaces it without a sound")
        XCTAssertFalse(notices.micNoticeRecently(at: start.addingTimeInterval(5 * 60)))
    }
}
