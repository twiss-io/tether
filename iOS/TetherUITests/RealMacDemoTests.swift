import XCTest

/// Opt-in only. Pairs with a real helper and can change the desktop.
final class RealMacDemoTests: XCTestCase {
    func testRealMacDemo() throws {
        guard ProcessInfo.processInfo.environment["TETHER_RUN_REAL_DEMO"] == "1" else {
            throw XCTSkip("Requires opt-in on an isolated test Mac")
        }
        guard let link = try? String(contentsOfFile: "/tmp/tether-demo.url", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              link.hasPrefix("tether://") else { throw XCTSkip("no real-Mac pairing link") }
        let app = XCUIApplication()
        app.launchArguments = ["-resetState", "-pairURL", link]
        app.launch()
        let pill = app.descendants(matching: .any)["connectionPill"]
        XCTAssertTrue(pill.waitForExistence(timeout: 60), "pairing didn't finish (was it allowed on the Mac?)")
        expectation(for: NSPredicate(format: "label CONTAINS 'Connected'"), evaluatedWith: pill)
        waitForExpectations(timeout: 30)
        sleep(2)

        func ask(_ text: String) {

            let f = app.textFields["askField"].exists ? app.textFields["askField"] : app.textViews["askField"]
            XCTAssertTrue(f.waitForExistence(timeout: 5))
            f.tap(); f.typeText(text)
            app.buttons["sendButton"].tap()
        }

        ask("what's 16 times 5")
        let eighty = app.staticTexts.containing(NSPredicate(format: "label CONTAINS '80'")).firstMatch
        XCTAssertTrue(eighty.waitForExistence(timeout: 30), "Tether didn't answer 16 × 5")
        sleep(3)

        ask("put Terminal on the left half of the screen")
        let screenshot = app.buttons["screenshot"]
        _ = app.buttons.matching(identifier: "screenshot").element(boundBy: 1).waitForExistence(timeout: 120)
        sleep(3)
        app.scrollViews.firstMatch.swipeDown()   // hide keyboard for the shot
        sleep(2)

        app.tabBars.buttons["Screen"].tap()
        app.buttons.matching(identifier: "screenButton").firstMatch.tap()
        XCTAssertTrue(app.buttons["controlToggle"].waitForExistence(timeout: 10))
        sleep(10)                         // live video from the real Mac
        app.buttons["closeScreen"].tap()
        sleep(2)
        _ = screenshot
    }

    /// Holds the live screen open with Control on, so the Mac's on-screen badge can be photographed.
    func testRealMacScreenForBadge() throws {
        guard ProcessInfo.processInfo.environment["TETHER_RUN_REAL_DEMO"] == "1" else {
            throw XCTSkip("Requires opt-in on an isolated test Mac")
        }
        guard let link = try? String(contentsOfFile: "/tmp/tether-demo.url", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              link.hasPrefix("tether://") else { throw XCTSkip("no real-Mac pairing link") }
        let app = XCUIApplication()
        app.launchArguments = ["-resetState", "-pairURL", link]
        app.launch()
        let pill = app.descendants(matching: .any)["connectionPill"]
        XCTAssertTrue(pill.waitForExistence(timeout: 60))
        expectation(for: NSPredicate(format: "label CONTAINS 'Connected'"), evaluatedWith: pill)
        waitForExpectations(timeout: 30)
        app.tabBars.buttons["Screen"].tap()
        app.buttons.matching(identifier: "screenButton").firstMatch.tap()
        XCTAssertTrue(app.buttons["controlToggle"].waitForExistence(timeout: 10))
        sleep(4)
        app.buttons["controlToggle"].tap()   // Control on (no input is sent)
        sleep(20)
        app.buttons["closeScreen"].tap()
    }
}
