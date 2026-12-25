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

    /// Lugichat is there at once: its page is made behind the feed, and it stays, with what the student has written, behind the other tabs.
    func testLugichatIsReadyAndKeepsWhatWasWritten() throws {
        guard let password = ProcessInfo.processInfo.environment["STORE_SHOTS_PASSWORD"], !password.isEmpty else {
            throw XCTSkip("needs the demo account: runs only in the Store screenshots workflow")
        }
        let app = XCUIApplication()
        app.launchEnvironment["LUGIPOD_AUTOLOGIN_EMAIL"] = "demo.student@lugipod.demo"
        app.launchEnvironment["LUGIPOD_AUTOLOGIN_PASSWORD"] = password
        app.launchEnvironment["LUGIPOD_TAB"] = "feed"
        app.launch()
        XCTAssertTrue(app.buttons["לוגיפיד"].firstMatch.waitForExistence(timeout: 60), "signed in")
        XCTAssertTrue(waitForPage(app), "the feed has content")
        sleep(12)   // the page is made behind the feed

        let loading = app.descendants(matching: .any)["page-loading"]
        tab(app, "לוגיצ׳אט")
        usleep(400_000)
        shoot("05-lugichat-at-once")
        XCTAssertFalse(loading.exists, "no loading view on the first press")
        let box = app.webViews.textFields.firstMatch
        XCTAssertTrue(box.waitForExistence(timeout: 10), "the place to write")
        box.tap()
        // the keyboard of a slow test machine can swallow the first letters: leave only once they are really in the box
        for _ in 0..<3 where box.value as? String != "2+2" {
            box.typeText("2+2")
            sleep(2)
        }
        XCTAssertEqual(box.value as? String, "2+2", "written before leaving")
        shoot("05-lugichat-writing")
        tab(app, "לוגיפיד")
        sleep(2)
        shoot("05-feed-between")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "the keyboard closed with the page it belongs to")
        tab(app, "לוגיצ׳אט")
        usleep(400_000)
        XCTAssertFalse(loading.exists, "no loading view on the way back")
        XCTAssertEqual(box.value as? String, "2+2", "what was written is still there")
        shoot("05-lugichat-again")
        box.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "one press and writing goes on")
        XCTAssertEqual(box.value as? String, "2+2", "still there while writing")
    }

    /// A page that did not open must not stay that way: coming back to its tab tries again, without a press on "try again".
    func testAFeedThatFailedComesBackByItself() throws {
        guard let password = ProcessInfo.processInfo.environment["STORE_SHOTS_PASSWORD"], !password.isEmpty else {
            throw XCTSkip("needs the demo account: runs only in the Store screenshots workflow")
        }
        let app = XCUIApplication()
        app.launchEnvironment["LUGIPOD_AUTOLOGIN_EMAIL"] = "demo.student@lugipod.demo"
        app.launchEnvironment["LUGIPOD_AUTOLOGIN_PASSWORD"] = password
        app.launchEnvironment["LUGIPOD_TAB"] = "feed"
        app.launchEnvironment["LUGIPOD_WEB_FAIL_ONCE"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons["נסו שוב"].firstMatch.waitForExistence(timeout: 60), "the forced failure shows")
        shoot("01-failed")
        tab(app, "הקבוצות")
        tab(app, "לוגיפיד")
        XCTAssertTrue(waitForPage(app), "the feed opened by itself")
        XCTAssertFalse(app.buttons["נסו שוב"].firstMatch.exists)
        shoot("01-came-back")
    }

    /// Uses the app the way a student does, photographs every step, and does not stop at the first thing that is missing: the feed (tapping
    /// through a clip, going on, a question), then every other place of the app that existed before the feed.
    func testTourOfTheWholeApp() throws {
        guard let password = ProcessInfo.processInfo.environment["STORE_SHOTS_PASSWORD"], !password.isEmpty else {
            throw XCTSkip("needs the demo account: runs only in the Store screenshots workflow")
        }
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchEnvironment["LUGIPOD_AUTOLOGIN_EMAIL"] = "demo.student@lugipod.demo"
        app.launchEnvironment["LUGIPOD_AUTOLOGIN_PASSWORD"] = password
        app.launchEnvironment["LUGIPOD_TAB"] = "feed"
        app.launch()
        XCTAssertTrue(app.buttons["לוגיפיד"].firstMatch.waitForExistence(timeout: 60), "signed in")
        XCTAssertTrue(waitForPage(app), "the feed has content")

        let web = app.webViews.firstMatch
        for card in 1...7 {
            sleep(3)
            shoot(String(format: "t%02d-feed", card))
            if card <= 2 {
                // a tap on the left goes on inside the clip
                for _ in 0..<3 { web.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.45)).tap(); usleep(900_000) }
                shoot(String(format: "t%02d-feed-inside", card))
            }
            web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72)).press(forDuration: 0.05, thenDragTo: web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)))
        }

        tab(app, "הקבוצות"); sleep(5); shoot("u01-groups")
        tab(app, "לוגיצ׳אט"); XCTAssertTrue(waitForPage(app), "Lugichat has content"); shoot("u02-lugichat")
        tab(app, "חברים"); sleep(5); shoot("u03-friends")
        tab(app, "עוד"); sleep(3); shoot("u04-more")
        for (n, name) in ["תרגול יומי", "השעות שלי", "השיעורים שלי"].enumerated() {
            tab(app, "עוד"); sleep(1)
            let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 8), name)
            row.tap(); sleep(6)
            shoot("u1\(n)-screen")
            // a covering screen closes with its first button; a tab needs nothing
            if !app.buttons["לוגיפיד"].firstMatch.isHittable {
                for close in ["סגירה", "סגור", "חזרה", "ביטול"] where app.buttons[close].firstMatch.exists { app.buttons[close].firstMatch.tap(); break }
                sleep(1)
                if !app.buttons["לוגיפיד"].firstMatch.isHittable { app.buttons.firstMatch.tap(); sleep(1) }
            }
        }
        tab(app, "לוגיפיד")
        XCTAssertTrue(waitForPage(app), "back in the feed")
        shoot("u20-back-in-feed")
        XCTAssertEqual(app.state, .runningForeground)
    }
}
