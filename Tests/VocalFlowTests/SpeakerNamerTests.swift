import XCTest
@testable import VocalFlow

/// `SpeakerNamer`: real names for the other side of a Google Meet call, from Deepgram's voices plus
/// what the Zibi extension saw in Meet.
final class SpeakerNamerTests: XCTestCase {
    private typealias Line = SpeakerNamer.Line
    private typealias Span = SpeakerNamer.Span
    private typealias Caption = SpeakerNamer.Caption

    private func line(_ voice: String?, _ start: Double, _ end: Double, _ text: String = "some words here") -> Line {
        Line(id: UUID(), voice: voice, start: start, end: end, text: text)
    }

    /// Riya (voice 1:0) and Aman (voice 1:1) take turns; Meet's indicator matches the audio.
    private func conversation(lag: Double = 0) -> (lines: [Line], spans: [Span]) {
        var lines: [Line] = [], spans: [Span] = []
        var t = 1000.0
        for i in 0..<8 {
            let riya = i % 2 == 0
            let length = 3.0 + Double(i % 3)
            lines.append(line(riya ? "1:0" : "1:1", t, t + length))
            spans.append(Span(name: riya ? "Riya" : "Aman", start: t + lag, end: t + length + lag))
            t += length + 0.6
        }
        return (lines, spans)
    }

    func testEachVoiceGetsTheNameMeetShowedWhileItTalked() {
        let (lines, spans) = conversation()
        let names = SpeakerNamer.names(for: lines, spans: spans, captions: [], remoteNames: ["Riya", "Aman"])
        for l in lines { XCTAssertEqual(names[l.id], l.voice == "1:0" ? "Riya" : "Aman") }
    }

    func testMeetsLagIsMeasuredNotAssumed() {
        let (lines, spans) = conversation(lag: 0.9)
        XCTAssertEqual(SpeakerNamer.estimateLag(lines: lines, spans: spans), 0.9, accuracy: 0.11)
        let names = SpeakerNamer.names(for: lines, spans: spans, captions: [], remoteNames: ["Riya", "Aman"])
        for l in lines { XCTAssertEqual(names[l.id], l.voice == "1:0" ? "Riya" : "Aman") }
    }

    /// Meet shows Aman for most of one of Riya's lines (his "mm-hm"s while she talks). Going by the
    /// indicator at that moment, as Granola's speaker tags do, would call it Aman's; it stays Riya's,
    /// because her voice was named over the whole meeting.
    func testAWrongIndicatorDoesNotRenameALine() {
        var (lines, spans) = conversation()
        let long = line("1:0", 2000, 2008)
        lines.append(long)
        spans.append(Span(name: "Riya", start: 2000, end: 2002))
        spans.append(Span(name: "Aman", start: 2002, end: 2007)) // Meet stuck on Aman while Riya talks
        spans.append(Span(name: "Riya", start: 2007, end: 2008))
        let own = SpeakerNamer.lineEvidence(long, spans: spans, captions: [])
        XCTAssertGreaterThan(own["Aman"] ?? 0, own["Riya"] ?? 0, "the moment alone points at Aman")
        let names = SpeakerNamer.names(for: lines, spans: spans, captions: [], remoteNames: ["Riya", "Aman"])
        XCTAssertEqual(names[long.id], "Riya")
    }

    /// Deepgram sometimes splits one person into two voices: both get her name.
    func testOnePersonSplitIntoTwoVoicesKeepsOneName() {
        var (lines, spans) = conversation()
        let split = line("1:2", 3000, 3005)
        lines.append(split)
        spans.append(Span(name: "Riya", start: 3000, end: 3005))
        let names = SpeakerNamer.names(for: lines, spans: spans, captions: [], remoteNames: ["Riya", "Aman"])
        XCTAssertEqual(names[split.id], "Riya")
    }

    /// Deepgram's speaker numbers restart when the socket reconnects, so "speaker 0" before and
    /// after a reconnect are different voices (callers key them by connection).
    func testVoicesFromDifferentConnectionsAreNamedSeparately() {
        let before = line("1:0", 100, 106), after = line("2:0", 200, 206)
        let spans = [Span(name: "Riya", start: 100, end: 106), Span(name: "Aman", start: 200, end: 206)]
        let names = SpeakerNamer.names(for: [before, after], spans: spans, captions: [], remoteNames: ["Riya", "Aman"])
        XCTAssertEqual(names[before.id], "Riya")
        XCTAssertEqual(names[after.id], "Aman")
    }

    func testMeetsCaptionsNameAVoiceWithoutTheIndicator() {
        let a = line("1:0", 100, 104, "Friday works, Priya will finish the pricing page")
        let b = line("1:1", 105, 108, "Can we move the launch to Monday?")
        let captions = [
            Caption(name: "Riya", text: "Friday works. Priya will finish the pricing page.", start: 100.8, end: 105),
            Caption(name: "Aman", text: "Can we move the launch to Monday", start: 105.7, end: 108.9),
        ]
        let names = SpeakerNamer.names(for: [a, b], spans: [], captions: captions, remoteNames: ["Riya", "Aman"])
        XCTAssertEqual(names[a.id], "Riya")
        XCTAssertEqual(names[b.id], "Aman")
    }

    func testAOneToOneCallNamesEveryLine() {
        let lines = [line("1:0", 10, 12), line(nil, 20, 22), line("1:1", 30, 31)]
        let names = SpeakerNamer.names(for: lines, spans: [], captions: [], remoteNames: ["Riya Sharma (You)", "Riya Sharma"])
        XCTAssertEqual(Set(names.values), ["Riya Sharma"])
        XCTAssertEqual(names.count, 3)
    }

    func testThinEvidenceLeavesSpeakerN() {
        let a = line("1:0", 100, 110)
        // Meet showed Aman for a quarter second of a ten-second line.
        let spans = [Span(name: "Aman", start: 105, end: 105.25)]
        let names = SpeakerNamer.names(for: [a], spans: spans, captions: [], remoteNames: ["Riya", "Aman"])
        XCTAssertNil(names[a.id])
    }

    func testNothingFromMeetNamesNothing() {
        let (lines, _) = conversation()
        XCTAssertTrue(SpeakerNamer.names(for: lines, spans: [], captions: [], remoteNames: []).isEmpty)
    }

    /// A line without a Deepgram voice is named from its own evidence when that's clear.
    func testALineWithoutAVoiceUsesItsOwnEvidence() {
        let a = line(nil, 100, 104)
        let spans = [Span(name: "Aman", start: 100, end: 104)]
        let names = SpeakerNamer.names(for: [a], spans: spans, captions: [], remoteNames: ["Riya", "Aman"])
        XCTAssertEqual(names[a.id], "Aman")
    }

    func testCleanDropsTheYouMarker() {
        XCTAssertEqual(SpeakerNamer.clean(" Riya Sharma (You), "), "Riya Sharma")
        XCTAssertEqual(SpeakerNamer.normalizedWords("Ça va? Très BIEN."), ["ca", "va", "tres", "bien"])
    }

    /// Real calls (2026-12-16): Meet listed the user like anyone else. The profile name finds them
    /// in any case; without it, the name whose indicator follows the user's own mic lines does.
    func testTheUserIsFoundInMeetsList() {
        let listed = ["Navjot Kumar Singh", "SNEHA MISHRA"]
        XCTAssertEqual(SpeakerNamer.userName(listed: listed, profileName: " Sneha Mishra ", spans: [], mine: [], theirs: []),
                       "SNEHA MISHRA")

        // Sneha's tile lights while she talks (and at one echo); Navjot's while the other side talks.
        let mine: [ClosedRange<TimeInterval>] = [0...3, 10...13, 20...23, 30...33]
        let theirs: [ClosedRange<TimeInterval>] = [5...8, 15...18, 25...28]
        let spans = [SpeakerNamer.Span(name: "SNEHA MISHRA", start: 0, end: 3),
                     SpeakerNamer.Span(name: "SNEHA MISHRA", start: 10, end: 13),
                     SpeakerNamer.Span(name: "SNEHA MISHRA", start: 20, end: 23),
                     SpeakerNamer.Span(name: "SNEHA MISHRA", start: 26, end: 27),
                     SpeakerNamer.Span(name: "Navjot Kumar Singh", start: 5, end: 8),
                     SpeakerNamer.Span(name: "Navjot Kumar Singh", start: 15, end: 18),
                     SpeakerNamer.Span(name: "Navjot Kumar Singh", start: 25.5, end: 28)]
        XCTAssertEqual(SpeakerNamer.userName(listed: listed, profileName: "", spans: spans, mine: mine, theirs: theirs),
                       "SNEHA MISHRA")
        XCTAssertEqual(SpeakerNamer.userName(listed: listed, profileName: "Asha", spans: spans, mine: mine, theirs: theirs),
                       "SNEHA MISHRA", "a profile name Meet doesn't list falls back to the indicator")
        // Too little to go on: nobody.
        XCTAssertNil(SpeakerNamer.userName(listed: listed, profileName: "", spans: Array(spans.prefix(2)),
                                           mine: Array(mine.prefix(2)), theirs: theirs))
        // An indicator that follows both sides equally isn't the user.
        let everywhere = (mine + theirs).map { SpeakerNamer.Span(name: "Room", start: $0.lowerBound, end: $0.upperBound) }
        XCTAssertNil(SpeakerNamer.userName(listed: ["Room"], profileName: "", spans: everywhere, mine: mine, theirs: theirs))
    }

    /// Extension 0.1.0 read Meet's doubled name element (a real call, 2026-12-16).
    func testCleanKeepsOneCopyOfADoubledName() {
        XCTAssertEqual(SpeakerNamer.clean("SNEHA MISHRASNEHA MISHRA"), "SNEHA MISHRA")
        XCTAssertEqual(SpeakerNamer.clean("Riya Sharma Riya Sharma"), "Riya Sharma")
        XCTAssertEqual(SpeakerNamer.clean("Ali Ali"), "Ali Ali", "a one-word name repeated is a real name")
        XCTAssertEqual(SpeakerNamer.clean("Anna"), "Anna")
    }
}
