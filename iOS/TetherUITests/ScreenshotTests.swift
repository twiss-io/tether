import XCTest

/// Captures the main screens for documentation (attachments in the test results). Needs `swift run FakeHelper`.
final class ScreenshotTests: XCTestCase {
    private func snap(_ app: XCUIApplication, _ name: String) {
        sleep(1)
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name; a.lifetime = .keepAlways
        add(a)
    }

    private func launch() throws -> XCUIApplication {
        let app = XCUIApplication()
        let link = try String(contentsOfFile: "/tmp/tether-uitest.url", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        app.launchArguments = ["-resetState", "-pairURL", link]
        app.launch()
        let pill = app.descendants(matching: .any)["connectionPill"]
        expectation(for: NSPredicate(format: "label CONTAINS 'Connected'"), evaluatedWith: pill)
        waitForExpectations(timeout: 20)
        return app
    }

    /// Types a request, sends it, and puts the keyboard away.
    private func ask(_ app: XCUIApplication, _ text: String) {
        let f = app.textFields["askField"].exists ? app.textFields["askField"] : app.textViews["askField"]
        _ = f.waitForExistence(timeout: 5)
        f.tap(); f.typeText(text); app.buttons["sendButton"].tap()
    }

    func testCaptureWelcomeAndHome() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetState"]
        app.launch()
        _ = app.buttons["scanButton"].waitForExistence(timeout: 10)
        snap(app, "01-pairing")
        app.terminate()
        snap(try launch(), "02-home")
    }

    func testCaptureWindows() throws {
        let app = try launch()
        ask(app, "Put Safari on the left and my trip notes on the right")
        _ = app.buttons["screenshot"].waitForExistence(timeout: 15)
        snap(app, "03-windows")
        app.buttons["chatsButton"].tap()
        snap(app, "07-chats")
        app.buttons["Close"].firstMatch.tap()
        app.tabBars.buttons["Screen"].tap()
        app.buttons.matching(identifier: "screenButton").firstMatch.tap()
        _ = app.buttons["controlToggle"].waitForExistence(timeout: 10)
        app.buttons["controlToggle"].tap()
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(4)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())   // app.screenshot() crops in landscape
        shot.name = "06-live-screen"; shot.lifetime = .keepAlways
        add(shot)
        XCUIDevice.shared.orientation = .portrait
    }

    func testCaptureApproval() throws {
        let app = try launch()
        app.buttons["backendPicker"].tap()
        app.buttons["Claude Code"].tap()
        app.buttons["backendPicker"].tap()
        app.buttons["demo-project"].tap()
        ask(app, "The checkout tests are failing. Find out why and fix it.")
        _ = app.buttons["allowButton"].waitForExistence(timeout: 15)
        snap(app, "04-approval")
        app.buttons["allowButton"].tap()
        _ = app.buttons["screenshot"].waitForExistence(timeout: 15)
        snap(app, "05-fixed")
    }
}
