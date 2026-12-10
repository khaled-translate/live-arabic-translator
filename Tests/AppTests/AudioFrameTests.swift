import XCTest
@testable import LiveArabicTranslator

final class AudioFrameTests: XCTestCase {
    func testRoundTrip() {
        let frame = AudioFrame(sampleRate: 44_100, samples: [0, 0.5, -0.5, 1])
        var decoder = AudioFrameDecoder()
        let frames = decoder.append(frame.encoded())
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0].sampleRate, 44_100, accuracy: 0.0001)
        XCTAssertEqual(frames[0].samples, [0, 0.5, -0.5, 1])
    }

    func testPartialDataWaitsForTheRest() {
        let frame = AudioFrame(sampleRate: 16_000, samples: [0.1, 0.2, 0.3, 0.4])
        let encoded = frame.encoded()
        var decoder = AudioFrameDecoder()
        let firstHalf = encoded.prefix(encoded.count / 2)
        XCTAssertTrue(decoder.append(Data(firstHalf)).isEmpty)
        let frames = decoder.append(encoded.suffix(encoded.count - firstHalf.count))
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0].samples.count, 4)
    }

    func testTwoFramesInOneChunk() {
        let a = AudioFrame(sampleRate: 48_000, samples: [1, 2, 3])
        let b = AudioFrame(sampleRate: 48_000, samples: [4, 5])
        var decoder = AudioFrameDecoder()
        let frames = decoder.append(a.encoded() + b.encoded())
        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(frames[0].samples, [1, 2, 3])
        XCTAssertEqual(frames[1].samples, [4, 5])
    }

    func testGarbageIsDropped() {
        var decoder = AudioFrameDecoder()
        XCTAssertTrue(decoder.append(Data([0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07,
                                           0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F])).isEmpty)
        let good = AudioFrame(sampleRate: 16_000, samples: [1])
        XCTAssertEqual(decoder.append(good.encoded()).count, 1)
    }

    func testEmptyFrameIsRejected() {
        let empty = AudioFrame(sampleRate: 16_000, samples: [])
        var decoder = AudioFrameDecoder()
        XCTAssertTrue(decoder.append(empty.encoded()).isEmpty)
    }
}
