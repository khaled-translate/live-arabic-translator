import XCTest
@testable import LiveArabicTranslator

final class GeminiTranslatorTests: XCTestCase {
    private func envelope(_ text: String) -> Data {
        let payload: [String: Any] = ["candidates": [["content": ["parts": [["text": text]]]]]]
        return try! JSONSerialization.data(withJSONObject: payload)
    }

    func testReadsTheJsonReply() throws {
        let reply = #"{"detected":"pt","arabic":"يا زلمة شو هالحكي"}"#
        let result = try GeminiTranslator.parse(envelope(reply))
        XCTAssertEqual(result.arabic, "يا زلمة شو هالحكي")
        XCTAssertEqual(result.detectedLanguage, "pt")
    }

    func testFallsBackToPlainTextWhenTheModelIgnoresTheJsonInstruction() throws {
        let result = try GeminiTranslator.parse(envelope("  هيدا الحكي بالعربي  "))
        XCTAssertEqual(result.arabic, "هيدا الحكي بالعربي")
        XCTAssertNil(result.detectedLanguage)
    }

    func testEmptyEnvelopeThrows() {
        XCTAssertThrowsError(try GeminiTranslator.parse(Data("{}".utf8)))
    }

    func testInstructionForbidsSoftening() {
        XCTAssertTrue(GeminiTranslator.instruction.contains("Never soften or censor"))
        XCTAssertTrue(GeminiTranslator.instruction.contains("Levantine"))
    }
}
