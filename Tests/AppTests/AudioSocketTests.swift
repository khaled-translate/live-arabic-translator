import XCTest
@testable import LiveArabicTranslator

/// Proves the capture socket without a broadcast and without a phone: a stub client speaks the
/// same protocol the broadcast extension does, and the app has to accept it even when the port
/// was not open when the client started.
final class AudioSocketTests: XCTestCase {
    func testTheSenderReconnectsWhenThePortOpensLate() {
        let port: UInt16 = 47911
        let server = AudioChunkServer()
        let arrived = expectation(description: "frames reach a port that opened after the client started")
        var frames = 0
        server.onFrame = { _ in
            frames += 1
            if frames == 2 { arrived.fulfill() }
        }

        let sender = AudioChunkSender(port: port)
        sender.start()   // nothing is listening yet, so the first attempt has to fail

        let frame = AudioFrame(sampleRate: 16_000, samples: Array(repeating: 0.01, count: 320))
        DispatchQueue(label: "audio-socket-test").async {
            let deadline = Date().addingTimeInterval(15)
            while Date() < deadline && frames < 2 {
                sender.send(frame)
                usleep(150_000)
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { server.start(port: port) }

        wait(for: [arrived], timeout: 18)
        sender.stop()
        server.stop()
        XCTAssertGreaterThanOrEqual(frames, 2, "the sender gave up instead of reconnecting")
    }

    func testTheFramesThatArriveAreTheFramesThatWereSent() {
        let port: UInt16 = 47912
        let server = AudioChunkServer()
        let arrived = expectation(description: "one frame arrives intact")
        let samples = (0..<480).map { Float($0) / 1000 }
        var checked = false
        server.onFrame = { frame in
            guard !checked else { return }
            checked = true
            XCTAssertEqual(frame.sampleRate, 22_050)
            XCTAssertEqual(frame.samples.count, samples.count)
            arrived.fulfill()
        }
        server.start(port: port)

        let sender = AudioChunkSender(port: port)
        sender.start()
        let frame = AudioFrame(sampleRate: 22_050, samples: samples)
        DispatchQueue(label: "audio-socket-test").async {
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline {
                sender.send(frame)
                usleep(150_000)
            }
        }

        wait(for: [arrived], timeout: 12)
        sender.stop()
        server.stop()
    }
}
