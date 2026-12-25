import XCTest

/// Runs against `swift run FakeHelper` on the Mac (127.0.0.1:47801), which writes a fresh pairing link after every pairing.
final class FlowTests: XCTestCase {
    private func launchPaired() throws -> XCUIApplication {
        let link = try String(contentsOfFile: "/tmp/tether-uitest.url", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let app = XCUIApplication()
        app.launchArguments = ["-resetState", "-pairURL", link]
        app.launch()
        let pill = app.descendants(matching: .any)["connectionPill"]
        XCTAssertTrue(pill.waitForExistence(timeout: 15), "home screen never appeared")
        let connected = NSPredicate(format: "label CONTAINS 'Connected'")
        expectation(for: connected, evaluatedWith: pill)
        waitForExpectations(timeout: 15)
        return app
    }

    private func ask(_ app: XCUIApplication, _ text: String) {
        let f = app.textFields["askField"].exists ? app.textFields["askField"] : app.textViews["askField"]
        XCTAssertTrue(f.waitForExistence(timeout: 5))
        f.tap()
        f.typeText(text)
        app.buttons["sendButton"].tap()
    }

    func testPairsViaLaunchURL() throws {
        _ = try launchPaired()
    }

    func testSpokenReplyPreferenceMatchesSettingsWithoutStartingVoice() throws {
        let app = try launchPaired()
        let home = app.switches["homeSpeakReplies"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 5))
        let initial = try XCTUnwrap(home.value as? String)
        home.tap()
        let updated = try XCTUnwrap(home.value as? String)
        XCTAssertNotEqual(initial, updated)
        app.descendants(matching: .any)["connectionPill"].firstMatch.tap()
        let settings = app.switches["settingsSpeakReplies"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertEqual(settings.value as? String, updated)
        settings.tap()
        XCTAssertEqual(settings.value as? String, initial)
        XCTAssertFalse(app.buttons["endTalk"].exists)
    }

    func testGuideCanBeDismissedAndReplayedWithoutStartingVoice() throws {
        let app = try launchPaired()
        let tour = app.buttons["homeGuide"]
        XCTAssertTrue(tour.waitForExistence(timeout: 5))
        tour.tap()
        let next = app.buttons["guideNext"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        next.tap()
        XCTAssertTrue(app.staticTexts["See your Mac"].waitForExistence(timeout: 5))
        app.buttons["guideClose"].tap()
        XCTAssertTrue(tour.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["endTalk"].exists)
        app.descendants(matching: .any)["connectionPill"].firstMatch.tap()
        app.buttons["settingsGuide"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Talk hands-free"].waitForExistence(timeout: 5))
    }

    func testSettingsExplainsWhereToFindSync() throws {
        let app = try launchPaired()
        app.descendants(matching: .any)["connectionPill"].firstMatch.tap()
        let sync = app.buttons["historySyncHelp"].firstMatch
        XCTAssertTrue(sync.waitForExistence(timeout: 5))
        sync.tap()
        XCTAssertTrue(app.staticTexts["Phones & Folders"].waitForExistence(timeout: 5))
    }

    func testTypedAskShowsStepsAnswerAndScreenshot() throws {
        let app = try launchPaired()
        ask(app, "open spotify")
        XCTAssertTrue(app.staticTexts["Done. Spotify is playing."].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["screenshot"].waitForExistence(timeout: 10))
    }

    func testConfirmCardAllowsAndDenies() throws {
        let app = try launchPaired()
        ask(app, "move notes to the trash")
        XCTAssertTrue(app.buttons["allowButton"].waitForExistence(timeout: 15))
        app.buttons["allowButton"].tap()
        XCTAssertTrue(app.staticTexts["Moved notes.txt to the Trash."].waitForExistence(timeout: 15))
        ask(app, "trash it again")
        XCTAssertTrue(app.buttons["denyButton"].waitForExistence(timeout: 15))
        app.buttons["denyButton"].tap()
        XCTAssertTrue(app.staticTexts["The user said no."].waitForExistence(timeout: 15))
    }

    func testBackendPickerShowsFolderForCodingAgents() throws {
        let app = try launchPaired()
        app.buttons["backendPicker"].tap()
        app.buttons["Claude Code"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["Choose a folder"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["backendPicker"].tap()
        app.buttons["demo-project"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["demo-project"].firstMatch.waitForExistence(timeout: 5))
    }

    func testScreenViewOpensWithControlOff() throws {
        let app = try launchPaired()
        app.tabBars.buttons["Screen"].tap()
        app.buttons.matching(identifier: "screenButton").firstMatch.tap()
        let toggle = app.buttons["controlToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertTrue(toggle.label.contains("View only"))
        toggle.tap()
        expectation(for: NSPredicate(format: "label CONTAINS 'Controlling'"), evaluatedWith: toggle)
        waitForExpectations(timeout: 10)
        app.buttons["closeScreen"].tap()
    }

    func testPastedLinkAsksForConfirmationFirst() throws {
        let link = try String(contentsOfFile: "/tmp/tether-uitest.url", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let app = XCUIApplication()
        app.launchArguments = ["-resetState"]
        app.launch()
        let field = app.textFields["pairLinkField"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap(); field.typeText(link)
        app.buttons["Pair"].tap()
        XCTAssertTrue(app.staticTexts["pairFingerprint"].waitForExistence(timeout: 5))   // nothing paired yet
        XCTAssertFalse(app.descendants(matching: .any)["connectionPill"].exists)
        app.buttons["confirmPair"].tap()
        let pill = app.descendants(matching: .any)["connectionPill"]
        XCTAssertTrue(pill.waitForExistence(timeout: 15))
    }

    func testLongCommandsAreApprovedFromTheFullReview() throws {
        let app = try launchPaired()
        ask(app, "trash the long list")
        let allow = app.buttons["allowButton"]
        XCTAssertTrue(allow.waitForExistence(timeout: 15))
        XCTAssertEqual(allow.label, "Review to allow")
        allow.tap()
        XCTAssertTrue(app.staticTexts["fullCommand"].waitForExistence(timeout: 5))
        app.swipeUp()
        app.buttons["reviewAllow"].tap()
        XCTAssertTrue(app.staticTexts["Moved notes.txt to the Trash."].waitForExistence(timeout: 15))
    }

    func testAnswersKeepCodeAndFileNames() throws {
        let app = try launchPaired()
        ask(app, "show me the code")
        XCTAssertTrue(app.staticTexts["Edit __init__.py like this:"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["print('hi')"].exists)
    }

    func testHistoryFindsEarlierRequests() throws {
        let app = try launchPaired()
        ask(app, "open spotify")
        XCTAssertTrue(app.staticTexts["Done. Spotify is playing."].waitForExistence(timeout: 15))
        app.buttons["chatsButton"].tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap(); search.typeText("playing")
        XCTAssertTrue(app.staticTexts["open spotify"].waitForExistence(timeout: 5))
    }

    func testNewChatStartsEmptyAndTheOldOneCanBeReopened() throws {
        let app = try launchPaired()
        ask(app, "open spotify")
        let answer = app.staticTexts["Done. Spotify is playing."]
        XCTAssertTrue(answer.waitForExistence(timeout: 15))
        app.buttons["newChatButton"].tap()
        XCTAssertTrue(app.staticTexts["What should your Mac do?"].waitForExistence(timeout: 5))
        XCTAssertFalse(answer.exists)
        app.buttons["chatsButton"].tap()
        app.staticTexts["open spotify"].firstMatch.tap()
        XCTAssertTrue(answer.waitForExistence(timeout: 5))
    }

    func testTheChatNeverNamesTheAssistantBehindIt() throws {
        let app = try launchPaired()
        XCTAssertEqual(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'atticus'")).count, 0)
    }

    private func code(_ app: XCUIApplication, _ text: String) {
        app.buttons["backendPicker"].tap()
        app.buttons["Claude Code"].tap()
        app.buttons["backendPicker"].tap()
        app.buttons["demo-project"].tap()
        ask(app, text)
    }

    func testAJobKeepsRunningWhileYouChatAndCanBeStopped() throws {
        let app = try launchPaired()
        code(app, "long job please")
        XCTAssertTrue(app.buttons["stopRequest"].waitForExistence(timeout: 10))
        app.buttons["newChatButton"].tap()
        XCTAssertTrue(app.buttons["otherJobs"].waitForExistence(timeout: 5))
        app.buttons["Go back to your Mac"].tap()
        ask(app, "open spotify")                                     // the Mac still takes requests
        XCTAssertTrue(app.staticTexts["Done. Spotify is playing."].waitForExistence(timeout: 15))
        app.buttons["otherJobs"].tap()
        XCTAssertTrue(app.staticTexts["Running now"].waitForExistence(timeout: 5))
        app.buttons["stopJob"].tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.staticTexts["Running now"])
        waitForExpectations(timeout: 15)
    }

    func testBrainCanBeSwapped() throws {
        let app = try launchPaired()
        app.descendants(matching: .any)["connectionPill"].firstMatch.tap()
        let picker = app.buttons["brainPicker"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        picker.tap()
        app.buttons["ChatGPT"].firstMatch.tap()
        expectation(for: NSPredicate(format: "label CONTAINS 'ChatGPT' OR value CONTAINS 'ChatGPT'"), evaluatedWith: picker)
        waitForExpectations(timeout: 10)
    }

    func testUsageShowsWhatYouAsked() throws {
        let app = try launchPaired()
        ask(app, "open spotify")
        XCTAssertTrue(app.staticTexts["Done. Spotify is playing."].waitForExistence(timeout: 15))
        app.descendants(matching: .any)["connectionPill"].firstMatch.tap()
        app.buttons["usageLink"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Usage"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["open spotify"].firstMatch.waitForExistence(timeout: 10))
    }

    func testMemoryCanBeSeenAndForgotten() throws {
        let app = try launchPaired()
        app.descendants(matching: .any)["connectionPill"].firstMatch.tap()
        app.buttons["memoryLink"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Memory"].waitForExistence(timeout: 5))
        let oat = app.staticTexts["I like my coffee with oat milk"].firstMatch
        XCTAssertTrue(oat.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["My sister is called Mei"].exists)
        oat.swipeLeft()
        app.buttons["Forget"].firstMatch.tap()
        XCTAssertTrue(oat.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["My sister is called Mei"].exists)
    }

    func testUnpairingGoesBackToPairing() throws {
        let app = try launchPaired()
        app.descendants(matching: .any)["connectionPill"].firstMatch.tap()
        app.buttons["Unpair this Mac"].tap()
        let confirm = app.buttons["Unpair"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.buttons["scanButton"].waitForExistence(timeout: 10))
    }
}
