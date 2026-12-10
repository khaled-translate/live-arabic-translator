import XCTest
@testable import LiveArabicTranslator

final class CaptionAssemblerTests: XCTestCase {
    func testShortPartialIsHeldBack() {
        let assembler = CaptionAssembler()
        XCTAssertNil(assembler.ingest(transcript: "hi", isFinal: false))
    }

    func testGrowingPartialIsReleasedOnce() {
        let assembler = CaptionAssembler()
        XCTAssertNil(assembler.ingest(transcript: "this is", isFinal: false))
        XCTAssertEqual(assembler.ingest(transcript: "this is a test", isFinal: false), "this is a test")
        XCTAssertNil(assembler.ingest(transcript: "this is a test", isFinal: false))
        XCTAssertNil(assembler.ingest(transcript: "this is a tes", isFinal: false))
        XCTAssertEqual(assembler.ingest(transcript: "this is a test of the", isFinal: false), "this is a test of the")
    }

    func testFinalIsAlwaysReleased() {
        let assembler = CaptionAssembler()
        _ = assembler.ingest(transcript: "hello there friend", isFinal: false)
        XCTAssertEqual(assembler.ingest(transcript: "hello there friend how are you", isFinal: true),
                       "hello there friend how are you")
        XCTAssertNil(assembler.ingest(transcript: "hello there friend how are you", isFinal: true))
    }

    func testEmptyTranscriptIsIgnored() {
        let assembler = CaptionAssembler()
        XCTAssertNil(assembler.ingest(transcript: "   ", isFinal: true))
    }

    func testResetForgetsState() {
        let assembler = CaptionAssembler()
        XCTAssertEqual(assembler.ingest(transcript: "one two three four", isFinal: false), "one two three four")
        assembler.reset()
        XCTAssertEqual(assembler.ingest(transcript: "one two three four", isFinal: false), "one two three four")
    }

    func testShrinkingTranscriptIsIgnored() {
        let assembler = CaptionAssembler()
        XCTAssertEqual(assembler.ingest(transcript: "the quick brown fox", isFinal: false), "the quick brown fox")
        XCTAssertNil(assembler.ingest(transcript: "the quick", isFinal: false))
    }
}
