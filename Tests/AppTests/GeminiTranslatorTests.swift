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

    func testFirstModelIsTheOneGoogleRecommendsForNewKeys() {
        XCTAssertEqual(GeminiTranslator.models.first, "gemini-3.5-flash-lite")
        XCTAssertTrue(GeminiTranslator.models.contains("gemini-2.5-flash"))
    }

    func testRetirementAnswersMoveToTheNextModel() {
        XCTAssertTrue(GeminiTranslator.isModelGone("HTTP 404 from gemini-2.5-flash: models/gemini-2.5-flash is no longer available to new users"))
        XCTAssertFalse(GeminiTranslator.isModelGone("HTTP 429 from gemini-3.5-flash-lite: quota"))
    }

    func testInstructionForbidsSoftening() {
        XCTAssertTrue(GeminiTranslator.instruction.contains("Never soften or censor"))
        XCTAssertTrue(GeminiTranslator.instruction.contains("Levantine"))
    }
}
