import XCTest
@testable import LiveArabicTranslator

final class ProfanityMapTests: XCTestCase {
    func testMapLoadsFromBundle() {
        let map = ProfanityMap.shared
        XCTAssertFalse(map.entries.isEmpty, "ProfanityMap.json did not load")
        XCTAssertEqual(map.sourceDescription, "bundled")
    }

    func testMaskHidesTheSwearingAndRestoreBringsTheStrongArabicBack() {
        let map = ProfanityMap.shared
        let masked = map.mask("Fuck off, man")
        XCTAssertFalse(masked.text.lowercased().contains("fuck"))
        XCTAssertEqual(masked.tokens.count, 1)
        let arabic = map.restore(masked.text, tokens: masked.tokens)
        XCTAssertTrue(arabic.contains("انقلع"))
    }

    func testSonOfABitchUsesTheStrongForm() {
        let map = ProfanityMap.shared
        let masked = map.mask("he is a son of a bitch")
        let arabic = map.restore(masked.text, tokens: masked.tokens)
        XCTAssertTrue(arabic.contains("ابن الشرموطة"))
    }

    func testOrdinaryTextIsUntouched() {
        let map = ProfanityMap.shared
        let masked = map.mask("The weather in Munich is cold today")
        XCTAssertEqual(masked.text, "The weather in Munich is cold today")
        XCTAssertTrue(masked.tokens.isEmpty)
    }
}
