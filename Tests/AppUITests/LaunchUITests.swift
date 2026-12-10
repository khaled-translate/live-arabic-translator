import XCTest

final class LaunchUITests: XCTestCase {
    func testAppLaunchesAndShowsCaptureScreen() {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()

        XCTAssertTrue(app.staticTexts["Live Arabic"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Start system capture"].exists)

        app.swipeUp()
        XCTAssertTrue(app.staticTexts["Floating captions"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["On this iPhone"].exists)
    }
}
