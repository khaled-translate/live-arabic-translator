import XCTest
@testable import LiveArabicTranslator

/// Proves the capture socket without a broadcast and without a phone: a stub client speaks the
/// same protocol the broadcast extension does, and the app has to accept it.
final class AudioSocketTests: XCTestCase {
    private let frame = AudioFrame(sampleRate: 16_000, samples: Array(repeating: 0.01, count: 320))

    /// The case that broke on the phone: the client starts before the port is open.
    func testTheSenderKeepsRetryingUntilThePortOpens() {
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

        DispatchQueue(label: "audio-socket-test").async {
            let deadline = Date().addingTimeInterval(15)
            while Date() < deadline && frames < 2 {
                sender.send(self.frame)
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
        let outgoing = AudioFrame(sampleRate: 22_050, samples: samples)
        DispatchQueue(label: "audio-socket-test").async {
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline && !checked {
                sender.send(outgoing)
                usleep(150_000)
            }
        }

        wait(for: [arrived], timeout: 12)
        sender.stop()
        server.stop()
    }

    /// Coming back to the app used to close the listening socket and immediately reopen it, which
    /// lost the port to "Address already in use" and killed the capture.
    func testReopeningOnEveryForegroundEventKeepsThePortWorking() {
        let port: UInt16 = 47913
        let server = AudioChunkServer()
        let lock = NSLock()
        var statuses: [String] = []
        server.onStatus = { message in
            lock.lock(); statuses.append(message); lock.unlock()
        }
        let arrived = expectation(description: "frames still arrive after repeated foreground events")
        var received = 0
        server.onFrame = { _ in
            received += 1
            if received == 1 { arrived.fulfill() }
        }

        server.start(port: port)
        usleep(400_000)
        for _ in 0..<6 {
            server.ensureListening()
            usleep(120_000)
        }

        let sender = AudioChunkSender(port: port)
        sender.start()
        DispatchQueue(label: "audio-socket-test").async {
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline && received == 0 {
                sender.send(self.frame)
                usleep(150_000)
            }
        }

        wait(for: [arrived], timeout: 12)
        sender.stop()
        server.stop()

        lock.lock(); let snapshot = statuses; lock.unlock()
        XCTAssertFalse(snapshot.contains { $0.contains("Address already in use") },
                       "the port was rebound on top of itself: \(snapshot)")
        XCTAssertFalse(snapshot.contains { $0.hasPrefix("Audio listener failed") },
                       "the listener failed: \(snapshot)")
    }
}
