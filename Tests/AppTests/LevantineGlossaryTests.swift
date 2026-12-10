import XCTest
@testable import LiveArabicTranslator

final class LevantineGlossaryTests: XCTestCase {
    func testReplacesCommonPhrases() {
        XCTAssertEqual(LevantineGlossary.apply(to: "لماذا تفعل هذا"), "ليش تفعل هذا")
        XCTAssertEqual(LevantineGlossary.apply(to: "لا أعرف"), "ما بعرف")
        XCTAssertEqual(LevantineGlossary.apply(to: "جيد جداً"), "منيح كتير")
        XCTAssertEqual(LevantineGlossary.apply(to: "الآن"), "هلق")
    }

    func testTwoWordPhraseWinsOverSingleWord() {
        XCTAssertEqual(LevantineGlossary.apply(to: "ماذا تفعل اليوم"), "شو بتعمل اليوم")
    }

    func testCollapsesWhitespace() {
        XCTAssertEqual(LevantineGlossary.apply(to: "  مرحبا   بالعالم  "), "مرحبا بالعالم")
    }

    func testLeavesPlainTextAlone() {
        XCTAssertEqual(LevantineGlossary.apply(to: "مرحبا بالعالم"), "مرحبا بالعالم")
    }

    func testEmptyInput() {
        XCTAssertEqual(LevantineGlossary.apply(to: ""), "")
    }
}
