import XCTest
@testable import VocalFlow

/// AI notes come back in the language the meeting was spoken in: Hinglish for Hindi, English for
/// English, otherwise that language.
final class NotesLanguageTests: XCTestCase {
    private func lines(_ texts: String...) -> [TranscriptSegment] {
        let note = UUID()
        return texts.enumerated().map { i, text in
            TranscriptSegment(id: UUID(), noteID: note, speaker: i % 2 == 0 ? .me : .them, text: text,
                              startMs: i * 2000, endMs: i * 2000 + 1500)
        }
    }

    func testHindiInDevanagariIsHinglish() {
        let said = lines("ये रिपोर्ट शुक्रवार तक भेज देना", "But इसके अलावा मुझे extension चाहिए", "Okay, done.")
        XCTAssertEqual(NoteEnhancer.spokenLanguage(said), .hinglish)
    }

    func testHindiInRomanLettersIsHinglish() {
        let said = lines("bhai deck ready hai bas review baaki hai", "theek hai, kal tak kar dena", "okay sure")
        XCTAssertEqual(NoteEnhancer.spokenLanguage(said), .hinglish)
    }

    func testEnglishIsEnglish() {
        let said = lines("Can we move the launch to Friday?", "Friday works. Priya will finish the pricing page.")
        XCTAssertEqual(NoteEnhancer.spokenLanguage(said), .english)
    }

    /// Deepgram wrote some Hindi speech in Telugu and Kannada script: still a Hindi meeting.
    func testMisheardIndicScriptsNextToDevanagariAreStillHinglish() {
        let said = lines("పేజ్ ల్యాండింగ్ పేజ్ మీద", "ಬೈ ಬೈ ಬೈ ದಿಕ್ಕತ್", "मुझे वह app launch करके दे देना", "ठीक है? And what next?")
        XCTAssertEqual(NoteEnhancer.spokenLanguage(said), .hinglish)
    }

    func testAnotherLanguageIsThatLanguage() {
        XCTAssertEqual(NoteEnhancer.spokenLanguage(lines("நாளை சந்திப்போம்", "சரி, நன்றி")), .other("Tamil"))
        XCTAssertEqual(NoteEnhancer.spokenLanguage(lines("¿Podemos mover la reunión al lunes?", "Sí, pero es muy tarde para mí.")),
                       .other("Spanish"))
        XCTAssertEqual(NoteEnhancer.spokenLanguage(lines("Nous pouvons déplacer la réunion, mais pas lundi.", "Oui, c'est très bien.")),
                       .other("French"))
        XCTAssertEqual(NoteEnhancer.spokenLanguage(lines("明日の会議は十時からです")), .other("Japanese"))
    }

    func testThePromptNamesTheLanguage() {
        let messages = NoteEnhancer.buildMessages(title: "Sync", userNotes: "",
                                                  segments: lines("ये रिपोर्ट शुक्रवार तक भेज देना"))
        XCTAssertTrue(messages[1]["content"]?.hasSuffix("Write the notes in: " + NoteEnhancer.NotesLanguage.hinglish.instruction) ?? false)
        XCTAssertTrue(messages[0]["content"]?.contains("never Devanagari") ?? false)
    }
}
