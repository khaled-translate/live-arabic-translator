import XCTest
@testable import LiveArabicTranslator

final class LanguageAutoDetectorTests: XCTestCase {
    func testDetectsGermanAfterTwoConfirmations() {
        let detector = LanguageAutoDetector()
        let german = "Der Wetterbericht sagt, dass es heute in München kalt wird und später regnet."
        XCTAssertNil(detector.observe(text: german, currentLanguage: "en"))
        XCTAssertEqual(detector.observe(text: german, currentLanguage: "en"), "de")
    }

    func testStaysWhenLanguageMatches() {
        let detector = LanguageAutoDetector()
        let english = "The weather in Munich is cold today and it will rain tonight."
        XCTAssertNil(detector.observe(text: english, currentLanguage: "en"))
        XCTAssertNil(detector.observe(text: english, currentLanguage: "en"))
    }

    func testIgnoresVeryShortText() {
        let detector = LanguageAutoDetector()
        XCTAssertNil(detector.observe(text: "ja", currentLanguage: "en"))
    }

    func testDifferentLanguagesDoNotAccumulate() {
        let detector = LanguageAutoDetector()
        let german = "Der Wetterbericht sagt, dass es heute in München kalt wird und später regnet."
        let french = "Le bulletin météo annonce qu'il fera froid aujourd'hui à Paris et qu'il pleuvra ce soir."
        XCTAssertNil(detector.observe(text: german, currentLanguage: "en"))
        XCTAssertNil(detector.observe(text: french, currentLanguage: "en"))
    }

    func testResetClearsConfirmations() {
        let detector = LanguageAutoDetector()
        let german = "Der Wetterbericht sagt, dass es heute in München kalt wird und später regnet."
        XCTAssertNil(detector.observe(text: german, currentLanguage: "en"))
        detector.reset()
        XCTAssertNil(detector.observe(text: german, currentLanguage: "en"))
    }

    func testPrimarySubtag() {
        XCTAssertEqual(LanguageAutoDetector.primarySubtag("zh-Hans"), "zh")
        XCTAssertEqual(LanguageAutoDetector.primarySubtag("en"), "en")
    }
}
