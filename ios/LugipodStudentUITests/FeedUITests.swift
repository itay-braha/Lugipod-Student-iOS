import XCTest

extension XCTestCase {
    /// Waits for a web tab: our loading view is gone and the page has something to press. False if it did not happen in time.
    @discardableResult
    func waitForPage(_ app: XCUIApplication, timeout: TimeInterval = 45) -> Bool {
        let loading = app.descendants(matching: .any)["page-loading"]
        let content = app.webViews.buttons.firstMatch
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if !loading.exists && content.exists {
                sleep(1)          // the fade, and pictures
                return true
            }
            sleep(1)
        }
        return false
    }
}

/// The feed in the REAL app, signed in as the App Review demo student: it must still be there after quick tab switching and a trip to
/// the background. Like StoreShotsUITests it runs only in the "Store screenshots" workflow (it needs the demo password).
final class FeedUITests: XCTestCase {
    private var dir: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["STORE_SHOTS_DIR"] ?? "/tmp/lugipod-store")
    }

    private func shoot(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: dir.appendingPathComponent("\(name).png"))
    }

    /// The bottom bar's button, by its exact name (the page has buttons with similar words).
    private func tab(_ app: XCUIApplication, _ name: String) {
        let button = app.buttons[name].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), name)
        button.tap()
    }

    func testFeedSurvivesTabSwitchingAndTheBackground() throws {
        guard let password = ProcessInfo.processInfo.environment["STORE_SHOTS_PASSWORD"], !password.isEmpty else {
            throw XCTSkip("needs the demo account: runs only in the Store screenshots workflow")
        }
        let app = XCUIApplication()
        // The DEBUG automatic sign-in (no typing, no tour, no permission prompt), straight to the feed.
        app.launchEnvironment["LUGIPOD_AUTOLOGIN_EMAIL"] = "demo.student@lugipod.demo"
        app.launchEnvironment["LUGIPOD_AUTOLOGIN_PASSWORD"] = password
        app.launchEnvironment["LUGIPOD_TAB"] = "feed"
        app.launch()

        XCTAssertTrue(app.buttons["לוגיפיד"].firstMatch.waitForExistence(timeout: 60), "signed in")
        XCTAssertTrue(waitForPage(app), "the feed has content")
        shoot("00-feed")

        for name in ["הקבוצות", "לוגיפיד", "לוגיצ׳אט", "לוגיפיד", "חברים", "עוד"] { tab(app, name) }
        tab(app, "לוגיפיד")
        XCTAssertTrue(waitForPage(app), "the feed is not blank after switching tabs")
        shoot("00-feed-after-tabs")

        XCUIDevice.shared.press(.home)
        sleep(3)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15), "still running")
        XCTAssertTrue(waitForPage(app), "the feed is not blank after the background")
        shoot("00-feed-after-background")

        tab(app, "לוגיצ׳אט")
        XCTAssertTrue(waitForPage(app), "Lugichat has content")
        shoot("04-lugichat")
        XCTAssertEqual(app.state, .runningForeground)
    }
}
