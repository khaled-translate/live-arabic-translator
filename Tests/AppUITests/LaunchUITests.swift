import XCTest

final class LaunchUITests: XCTestCase {
    func testAppLaunchesAndShowsCaptureScreen() {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()

        XCTAssertTrue(app.staticTexts["Live Arabic"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Speak, and the Arabic caption appears"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["sourceLanguagePicker"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["captureSourceLink"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["broadcastPicker"].exists,
                       "the broadcast picker belongs behind the audio source screen")
    }
}
