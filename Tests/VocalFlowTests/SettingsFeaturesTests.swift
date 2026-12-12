import XCTest
@testable import VocalFlow

final class UserProfileTests: XCTestCase {
    func testEmptyProfileAddsNothing() {
        XCTAssertNil(UserProfile().promptContext)
        XCTAssertNil(UserProfile(name: "  ", jobTitle: "", company: " ", companyAbout: "\n").promptContext)
    }

    func testFullProfile() {
        let context = UserProfile(name: "Asha Rao", jobTitle: "Product Manager",
                                  company: "Acme", companyAbout: "B2B payments platform").promptContext
        XCTAssertEqual(context, """
        "Me" in the transcript is Asha Rao, Product Manager at Acme.
        About their company: B2B payments platform
        """)
    }

    func testRoleWithoutName() {
        XCTAssertEqual(UserProfile(jobTitle: "Founder").promptContext, "\"Me\" in the transcript is Founder.")
    }

    func testProfileReachesTheNotesPrompt() {
        let messages = NoteEnhancer.buildMessages(title: "Sync", userNotes: "", segments: [],
                                                  profile: UserProfile(name: "Asha"))
        XCTAssertTrue(messages[1]["content"]?.hasPrefix("About me:\n\"Me\" in the transcript is Asha.") ?? false)
    }
}

final class CalendarLinkTests: XCTestCase {
    func testFindsMeetingLinksInEventText() {
        XCTAssertEqual(CalendarService.videoLink(inText: "Join: https://meet.google.com/abc-defg-hij")?.host,
                       "meet.google.com")
        XCTAssertEqual(CalendarService.videoLink(inText: "Zoom https://us02web.zoom.us/j/123?pwd=x")?.host,
                       "us02web.zoom.us")
        XCTAssertNotNil(CalendarService.videoLink(inText: "https://teams.microsoft.com/l/meetup-join/xyz"))
    }

    func testIgnoresOtherLinksAndLookalikes() {
        XCTAssertNil(CalendarService.videoLink(inText: "Agenda: https://docs.google.com/doc/123"))
        XCTAssertNil(CalendarService.videoLink(inText: "https://notzoom.us.evil.com/j/1"))
        XCTAssertNil(CalendarService.videoLink(inText: "Room 4B"))
    }
}

final class CallAppTests: XCTestCase {
    func testHelperProcessesMapToTheirApp() {
        XCTAssertEqual(CallApp.normalize("com.google.Chrome.helper.Renderer"), "com.google.Chrome")
        XCTAssertEqual(CallApp.normalize("com.google.Chrome.helper"), "com.google.Chrome")
        XCTAssertEqual(CallApp.normalize("us.zoom.xos"), "us.zoom.xos")
        XCTAssertEqual(CallApp.normalize("com.apple.WebKit.GPU"), "com.apple.Safari")
        XCTAssertEqual(CallApp.normalize("com.apple.CoreSpeech"), "com.apple.CoreSpeech",
                       "system services keep their id (and are filtered out as non-apps)")
    }
}

@MainActor
final class ExportTests: XCTestCase {
    func testMarkdownContainsNotesAndTranscript() {
        var note = Note.newLocal(title: "Pricing review")
        note.enhancedNotes = "### Pricing\n- $10/month"
        note.userNotes = "ask about discounts"
        let segments = [
            TranscriptSegment(id: UUID(), noteID: note.id, speaker: .them, text: "Ten dollars.", startMs: 0, endMs: 900),
            TranscriptSegment(id: UUID(), noteID: note.id, speaker: .me, text: "Okay.", startMs: 6_000, endMs: 6_500),
        ]
        let markdown = NotesStore.markdown(for: note, segments: segments)
        XCTAssertTrue(markdown.hasPrefix("# Pricing review\n"))
        XCTAssertTrue(markdown.contains("## Notes\n\n### Pricing\n- $10/month"))
        XCTAssertTrue(markdown.contains("## My notes\n\nask about discounts"))
        XCTAssertTrue(markdown.contains("**Them** [00:00]: Ten dollars."))
        XCTAssertTrue(markdown.contains("**Me** [00:06]: Okay."))
    }

    func testSafeFileNames() {
        XCTAssertEqual(NotesStore.safeFileName("2026-12-10 Q1/Q2: plan?"), "2026-12-10 Q1-Q2- plan-")
        XCTAssertLessThanOrEqual(NotesStore.safeFileName(String(repeating: "a", count: 500)).count, 120)
    }
}
