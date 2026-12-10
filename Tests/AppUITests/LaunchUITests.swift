import XCTest

final class LaunchUITests: XCTestCase {
    func testAppLaunchesAndShowsCaptureScreen() {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()

        XCTAssertTrue(app.staticTexts["Live Arabic"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Start system capture"].exists)
        XCTAssertTrue(app.switches["pipToggle"].exists)
        XCTAssertTrue(app.staticTexts["No captions yet."].exists)
        XCTAssertTrue(app.descendants(matching: .any)["broadcastPicker"].exists)
    }
}
