import XCTest

final class LiftIQUITests: XCTestCase {

    func testAppLaunches() throws {
        let app = XCUIApplication()
        app.launch()

        // Verify the welcome screen appears (CI simulators cold-start slowly).
        // Query the wordmark by identifier so styling or the app's name can change.
        XCTAssertTrue(app.staticTexts["wordmark"].waitForExistence(timeout: 30))
    }
}
