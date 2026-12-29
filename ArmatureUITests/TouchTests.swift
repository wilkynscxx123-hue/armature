import XCTest

final class TouchTests: XCTestCase {
    func testLaunch() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "launch"; shot.lifetime = .keepAlways; add(shot)
    }
}
