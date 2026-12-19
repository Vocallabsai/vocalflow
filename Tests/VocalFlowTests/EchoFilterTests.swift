import XCTest
@testable import VocalFlow

final class EchoFilterTests: XCTestCase {
    private let noteID = UUID()

    private func me(_ text: String, _ start: Int, _ end: Int) -> TranscriptSegment {
        TranscriptSegment(id: UUID(), noteID: noteID, speaker: .me, text: text, startMs: start, endMs: end)
    }

    private func them(_ text: String, _ start: Int, _ end: Int) -> TranscriptSegment {
        TranscriptSegment(id: UUID(), noteID: noteID, speaker: .them, text: text, startMs: start, endMs: end,
                          speakerName: "Speaker 1")
    }

    func testTheMicHearingTheSpeakersIsEcho() {
        let theirs = [them("We will launch the beta on Friday.", 10_000, 13_000)]
        XCTAssertTrue(EchoFilter.isEcho(me("we'll launch the beta on friday", 10_400, 13_200), otherSide: theirs))
        XCTAssertTrue(EchoFilter.isEcho(me("We will launch the beta on Friday.", 10_300, 13_100), otherSide: theirs))
    }

    func testAnEchoSplitAcrossTheirLinesIsStillEcho() {
        let theirs = [them("We will launch the beta", 10_000, 11_500), them("on Friday after the review.", 11_600, 13_500)]
        XCTAssertTrue(EchoFilter.isEcho(me("we will launch the beta on friday after the review", 10_200, 13_700),
                                        otherSide: theirs))
    }

    func testWhatTheUserSaysStays() {
        let theirs = [them("We will launch the beta on Friday.", 10_000, 13_000)]
        XCTAssertFalse(EchoFilter.isEcho(me("I think we should wait for the design review first", 13_500, 16_000),
                                         otherSide: theirs))
        XCTAssertFalse(EchoFilter.isEcho(me("We will launch the beta on Friday.", 30_000, 33_000), otherSide: theirs),
                       "the same words long after are the user repeating them, not echo")
        XCTAssertFalse(EchoFilter.isEcho(me("We will launch the beta on Friday.", 10_000, 13_000), otherSide: []),
                       "without system audio the mic is the only record")
    }

    func testTheUserTalkingOverTheEchoStays() {
        let theirs = [them("the beta is on Friday", 10_000, 12_000)]
        XCTAssertFalse(EchoFilter.isEcho(
            me("sorry to cut in but can we move the beta because the pricing page is not ready", 10_200, 15_000),
            otherSide: theirs))
    }

    func testShortLinesNeedAnExactMatch() {
        XCTAssertTrue(EchoFilter.isEcho(me("Yes.", 5_000, 5_400), otherSide: [them("yes", 4_900, 5_300)]))
        XCTAssertFalse(EchoFilter.isEcho(me("Okay.", 5_000, 5_400), otherSide: [them("okay so the plan is", 4_800, 6_000)]),
                       "the user may answer with a word the other side also used")
    }

    // A real call, 2026-12-19 (times in ms from the start).

    func testTheirWordsInsideTheUsersSentenceAreCutOut() {
        let theirs = [them("Nice. Nice. The exam looks fine.", 48_000, 52_800), them("हो गया तेरा?", 52_800, 55_500),
                      them("अच्छा मतलब एक बचा.", 55_500, 59_600)]
        XCTAssertEqual(EchoFilter.trimmed(me("क्या? Exam हो गया तेरा? एक ही exam हुआ अभी.", 52_700, 57_000), otherSide: theirs),
                       "क्या? Exam एक ही exam हुआ अभी.")
        XCTAssertEqual(EchoFilter.trimmed(me("अच्छा मतलब एक बचा? अभी तो बहुत बार", 57_000, 60_500), otherSide: theirs),
                       "अभी तो बहुत बार")
        XCTAssertEqual(EchoFilter.trimmed(me("हो गया तेरा", 52_900, 55_000), otherSide: theirs), "", "all theirs")
    }

    func testAMicLineInsideTheirsIsEchoEvenWhenHeardDifferently() {
        // The same audio, heard as English on one stream and Hindi on the other.
        let theirs = [them("Nice. Nice. The exam looks fine.", 48_000, 52_800)]
        XCTAssertTrue(EchoFilter.isEcho(me("Nice. तरह exam होता है?", 48_500, 52_700), otherSide: theirs))
        XCTAssertFalse(EchoFilter.isEcho(me("Nice. तरह exam होता है?", 53_500, 57_700), otherSide: theirs),
                       "not inside their line: the user's own words")
    }

    func testTheUsersOwnWordsAreNotCut() {
        let theirs = [them("the beta is on Friday", 10_000, 12_000)]
        XCTAssertNil(EchoFilter.trimmed(
            me("sorry to cut in but can we move the beta because the pricing page is not ready", 10_200, 15_000),
            otherSide: theirs), "two shared words aren't their sentence")
        let earlier = [them("अच्छा मतलब एक बचा.", 55_500, 59_600)]
        XCTAssertNil(EchoFilter.trimmed(me("अभी तो बहुत बार, अच्छा मतलब एक बचा", 61_000, 66_000), otherSide: earlier),
                     "said again after they finished: the user repeating it")
        XCTAssertNil(EchoFilter.trimmed(me("हो गया तेरा", 52_900, 55_000), otherSide: []), "no system audio")
    }

    func testWords() {
        XCTAssertEqual(EchoFilter.words("Don't — launch, on FRIDAY!"), ["dont", "launch", "on", "friday"])
        XCTAssertEqual(EchoFilter.words("कल मिलते हैं"), ["कल", "मिलते", "हैं"])
    }
}
