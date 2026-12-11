import XCTest
@testable import LiveArabicTranslator

final class AudioRingTests: XCTestCase {
    func testNothingToReadWhenCaughtUp() {
        let result = RingCursor.available(write: 100, read: 100, capacity: 1000)
        XCTAssertEqual(result.count, 0)
        XCTAssertEqual(result.skipped, 0)
    }

    func testReadsWhatWasWritten() {
        let result = RingCursor.available(write: 300, read: 100, capacity: 1000)
        XCTAssertEqual(result.count, 200)
        XCTAssertEqual(result.skipped, 0)
    }

    func testLappedReaderLosesTheOldestAudio() {
        let result = RingCursor.available(write: 5000, read: 100, capacity: 1000)
        XCTAssertEqual(result.count, 1000)
        XCTAssertEqual(result.skipped, 3900)
    }

    func testASingleSegmentWhenItDoesNotWrap() {
        let segments = RingCursor.segments(start: 10, count: 100, capacity: 1000)
        XCTAssertEqual(segments.count, 1)
        XCTAssertEqual(segments[0].offset, 10)
        XCTAssertEqual(segments[0].length, 100)
    }

    func testTwoSegmentsAcrossTheEnd() {
        let segments = RingCursor.segments(start: 950, count: 100, capacity: 1000)
        XCTAssertEqual(segments.count, 2)
        XCTAssertEqual(segments[0].offset, 950)
        XCTAssertEqual(segments[0].length, 50)
        XCTAssertEqual(segments[1].offset, 0)
        XCTAssertEqual(segments[1].length, 50)
    }

    func testSegmentsCoverTheWholeBufferInOrder() {
        // Writing 100 frames starting at 950 must land 50 at 950 and 50 at 0, in that order.
        let segments = RingCursor.segments(start: 950, count: 100, capacity: 1000)
        var source = 0
        var landed: [(offset: Int, length: Int, source: Int)] = []
        for segment in segments {
            landed.append((segment.offset, segment.length, source))
            source += segment.length
        }
        XCTAssertEqual(landed.map(\.source), [0, 50])
        XCTAssertEqual(landed.map(\.offset), [950, 0])
        XCTAssertEqual(source, 100)
    }

    func testOneMinuteOfAudioFitsTheRing() {
        XCTAssertEqual(AudioRing.capacityFrames, 960_000)
        XCTAssertEqual(AudioRing.sampleRate, 16_000)
    }
}
