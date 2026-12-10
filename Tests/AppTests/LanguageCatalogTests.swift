import XCTest
@testable import LiveArabicTranslator

final class LanguageCatalogTests: XCTestCase {
    func testCandidateListIsBroadAndUnique() {
        let codes = LanguageCatalog.candidates.map(\.code)
        XCTAssertEqual(Set(codes).count, codes.count, "duplicate language codes")
        XCTAssertTrue(codes.contains("en"))
        XCTAssertTrue(codes.contains("de"))
        XCTAssertTrue(codes.contains("tr"))
        XCTAssertGreaterThanOrEqual(codes.count, 12)
    }

    func testTargetIsArabic() {
        XCTAssertEqual(LanguageCatalog.target, "ar")
    }

    func testUsableRequiresBothSpeechAndTranslation() {
        let option = LanguageOption(code: "de", name: "German")
        XCTAssertTrue(LanguageSupport(option: option, speechAvailable: true, onDeviceSpeech: true, translation: .installed).isUsable)
        XCTAssertFalse(LanguageSupport(option: option, speechAvailable: false, onDeviceSpeech: false, translation: .installed).isUsable)
        XCTAssertFalse(LanguageSupport(option: option, speechAvailable: true, onDeviceSpeech: true, translation: .unsupported).isUsable)
    }
}
