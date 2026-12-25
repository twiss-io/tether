import XCTest

/// No audio or real Mac permissions. The command-like URLs must never trigger actions.
final class SurfaceTests: XCTestCase {
    func testActivityLinksCannotStartVoiceOrSendRequests() throws {
        let link = try String(contentsOfFile: "/tmp/tether-uitest.url", encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let app = XCUIApplication()
        app.launchArguments = ["-resetState", "-pairURL", link]
        app.launch()
        XCTAssertTrue(app.buttons["talkButton"].waitForExistence(timeout: 15))
        for unsafe in ["tether://job/talk", "tether://job/screen", "tether://job/\(UUID())", "tether://job/\(UUID())?request=open"] {
            app.open(try XCTUnwrap(URL(string: unsafe)))
            XCTAssertTrue(app.buttons["talkButton"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["endTalk"].exists)
            XCTAssertFalse(app.buttons["stopRequest"].exists)
            XCTAssertFalse(app.buttons["controlToggle"].exists)
            XCTAssertFalse(app.navigationBars["Chats"].exists)
        }
    }
}
