import XCTest

final class PipelineSelfTestUITests: XCTestCase {
    func testSpokenClipRunsThroughTheWholePipeline() {
        let app = XCUIApplication()
        app.launchArguments = ["-pipelineSelfTest"]
        app.launch()

        // System permission prompts belong to SpringBoard, not to the app under test.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let permissionDeadline = Date().addingTimeInterval(40)
        while Date() < permissionDeadline {
            for source in [springboard, app] {
                let allow = source.alerts.buttons["Allow"]
                if allow.exists {
                    allow.tap()
                    break
                }
                let ok = source.alerts.buttons["OK"]
                if ok.exists {
                    ok.tap()
                    break
                }
            }
            usleep(400_000)
        }

        XCTAssertTrue(app.staticTexts["selfTestDone"].waitForExistence(timeout: 240))

        let lines = app.staticTexts.matching(identifier: "selfTestLine").allElementsBoundByIndex.map { $0.label }
        print("SELFTEST-REPORT-BEGIN")
        for line in lines { print("SELFTEST| \(line)") }
        print("SELFTEST-REPORT-END")

        XCTAssertTrue(lines.contains { $0.hasPrefix("default audio source: broadcast") },
                      "broadcast is not the default capture source")
        XCTAssertTrue(lines.contains { $0.hasPrefix("clip:") }, "no audio clip was produced")
        XCTAssertTrue(lines.contains { $0.hasPrefix("transcript:") }, "no transcript was reported")
        XCTAssertTrue(lines.contains { $0.hasPrefix("lang en:") }, "no language support table")

        // The socket itself: the stub client speaks the broadcast extension's protocol.
        XCTAssertTrue(lines.contains { $0.hasPrefix("server: Capture extension connected") },
                      "the stub client never connected to the capture port")

        // The audio really reached the recognizer: the words come back, not just some text.
        if let transcript = lines.first(where: { $0.hasPrefix("transcript:") })?.lowercased() {
            XCTAssertTrue(transcript.contains("munich") || transcript.contains("weather"),
                          "the transcript did not contain the spoken words: \(transcript)")
        }

        // The last link either produces Arabic or says why it cannot. On the simulator the
        // translation models are not installed, so this asserts the step ran and explained itself.
        XCTAssertTrue(lines.contains { $0.hasPrefix("arabic:") || $0.hasPrefix("translation unavailable:") },
                      "the translation step neither produced Arabic nor reported a reason")

        // The stall path: the policy must fire on buffers without results, the restart must
        // recover, and a caption must still come out of the next utterance.
        XCTAssertTrue(lines.contains { $0.hasPrefix("restart fired:") },
                      "the stall policy never fired while buffers were being handed over")
        XCTAssertTrue(lines.contains { $0.hasPrefix("restart scenario: recogniser restarted") },
                      "the recogniser was not restarted after the stall")
        if let after = lines.first(where: { $0.hasPrefix("restart transcript:") })?.lowercased() {
            XCTAssertTrue(after.contains("bread") || after.contains("milk") || after.contains("home"),
                          "nothing was recognised after the restart: \(after)")
        } else {
            XCTFail("no line reported a transcript after the restart")
        }
        XCTAssertFalse(lines.contains { $0.contains("CancellationError") },
                       "a cancellation error reached the log or a caption")
    }
}
