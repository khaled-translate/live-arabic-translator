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

        XCTAssertTrue(lines.contains { $0.hasPrefix("clip:") }, "no audio clip was produced")
        XCTAssertTrue(lines.contains { $0.hasPrefix("transcript:") }, "no transcript was reported")
        XCTAssertTrue(lines.contains { $0.hasPrefix("lang en:") }, "no language support table")
    }
}
