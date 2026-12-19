import XCTest
@testable import VocalFlow

/// Settings → Calendar → Disconnect: Panda reads no events while disconnected, whatever macOS allows.
@MainActor
final class CalendarDisconnectTests: XCTestCase {
    func testADisconnectedCalendarIsNotReadEvenIfAllowed() {
        let saved = UserDefaults.standard.object(forKey: "calendar_disconnected")
        defer { UserDefaults.standard.set(saved, forKey: "calendar_disconnected") }
        let appState = AppState()
        appState.calendarDisconnected = true
        let calendar = CalendarService(appState: appState)
        calendar.reload()
        XCTAssertFalse(calendar.isAuthorized)
        XCTAssertFalse(calendar.accessDenied, "not a macOS refusal: Settings offers Connect")
        XCTAssertTrue(calendar.upcoming.isEmpty)
        XCTAssertTrue(calendar.calendars.isEmpty)
    }
}
