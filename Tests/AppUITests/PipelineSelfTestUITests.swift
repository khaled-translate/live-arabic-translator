import XCTest

final class PipelineSelfTestUITests: XCTestCase {
    func testSpokenClipRunsThroughTheWholePipeline() {
        let app = XCUIApplication()
        app.launchArguments = ["-pipelineSelfTest"]
        app.launch()

        let permissionDeadline = Date().addingTimeInterval(25)
        while Date() < permissionDeadline {
            if app.alerts.buttons["Allow"].exists {
                app.alerts.buttons["Allow"].tap()
                break
            }
            if app.alerts.buttons["OK"].exists {
                app.alerts.buttons["OK"].tap()
                break
            }
            usleep(300_000)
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
