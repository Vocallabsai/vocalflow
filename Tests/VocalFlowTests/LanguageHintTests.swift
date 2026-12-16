import XCTest
@testable import VocalFlow

/// Language hints for Deepgram's Nova-3 "multi" (so Hinglish isn't heard as Telugu or Kannada).
final class LanguageHintTests: XCTestCase {
    func testMultiOnNova3SendsEachHintOnce() {
        let items = DeepgramService.languageHintItems(model: "nova-3-general", language: "multi", hints: ["en", "hi", "en"])
        XCTAssertEqual(items, [URLQueryItem(name: "language_hint", value: "en"), URLQueryItem(name: "language_hint", value: "hi")])
    }

    func testOtherLanguagesAndModelsSendNone() {
        XCTAssertTrue(DeepgramService.languageHintItems(model: "nova-3-general", language: "hi", hints: ["en", "hi"]).isEmpty)
        XCTAssertTrue(DeepgramService.languageHintItems(model: "nova-2-general", language: "multi", hints: ["en", "hi"]).isEmpty)
        XCTAssertTrue(DeepgramService.languageHintItems(model: "nova-3-general", language: "multi", hints: []).isEmpty)
    }

    func testOnlyHintableCodesAreOffered() {
        let codes = AppState.hintableLanguages.map(\.code)
        XCTAssertEqual(Set(codes).count, codes.count)
        XCTAssertTrue(codes.contains("hi") && codes.contains("en"))
    }
}
