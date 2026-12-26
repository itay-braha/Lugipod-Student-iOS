import XCTest

/// Fingers inside the clips of the REAL app: tapping an answer, dragging a drawing, and swiping to the next card from the very places
/// that can be dragged. Runs only in the "Store screenshots" workflow (it needs the demo password).
final class FeedHandsUITests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }
    private var dir: URL { URL(fileURLWithPath: env["STORE_SHOTS_DIR"] ?? "/tmp/lugipod-store") }
    private var log: [String] = []

    private func shoot(_ name: String) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent("\(name).png"))
    }

    private func note(_ ok: Bool, _ what: String) {
        log.append("\(ok ? "ok   " : "ERROR") \(what)")
        XCTAssertTrue(ok, what)
        try? log.joined(separator: "\n").write(to: dir.appendingPathComponent("hands-\(name.contains("Live") ? "live" : "clips").txt"), atomically: true, encoding: .utf8)
    }

    private func launch(_ more: [String: String] = [:]) throws -> XCUIApplication {
        guard let password = env["STORE_SHOTS_PASSWORD"], !password.isEmpty else {
            throw XCTSkip("needs the demo account: runs only in the Store screenshots workflow")
        }
        continueAfterFailure = true
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let app = XCUIApplication()
        app.launchEnvironment["LUGIPOD_AUTOLOGIN_EMAIL"] = "demo.student@lugipod.demo"
        app.launchEnvironment["LUGIPOD_AUTOLOGIN_PASSWORD"] = password
        app.launchEnvironment["LUGIPOD_TAB"] = "feed"
        for (k, v) in more { app.launchEnvironment[k] = v }
        app.launch()
        XCTAssertTrue(app.buttons["לוגיפיד"].firstMatch.waitForExistence(timeout: 60), "signed in")
        XCTAssertTrue(waitForPage(app), "the feed has content")
        return app
    }

    // MARK: - every drawing, on a page that says where things are (website repo: scripts/feed-sheet.ts --page)

    private struct Probe: Decodable {
        let mark: [Double]
        let tall: Double
        let card: Double
        let title: String
        let beat: Int
        let drags: Bool
        let options: [[Double]]
        let right: Int?
        let hold: [Double]?
        let to: [[Double]]
        let ended: Bool
        let hands: Int
        let answers: Int
    }

    private func probe(_ app: XCUIApplication) -> Probe? {
        let said = app.webViews.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'PROBE'")).firstMatch
        guard said.exists, let data = said.label.dropFirst(6).data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(Probe.self, from: data)
    }

    /// Asks until it is so, for a few seconds.
    private func wait(_ app: XCUIApplication, _ seconds: Double = 5, until: (Probe) -> Bool) -> Probe? {
        let end = Date().addingTimeInterval(seconds)
        var last: Probe?
        repeat {
            if let p = probe(app) {
                last = p
                if until(p) { return p }
            }
            usleep(150_000)
        } while Date() < end
        return last
    }

    /// Where the page begins inside the web view: under the clock of the phone.
    private var origin = CGVector.zero

    private func findOrigin(_ app: XCUIApplication, _ web: XCUIElement) {
        guard let p = wait(app, 10, until: { $0.mark[0] > 0 }) else { return }
        let topics = app.webViews.buttons.matching(NSPredicate(format: "label CONTAINS 'בשבילך'")).firstMatch
        guard topics.waitForExistence(timeout: 5) else { return }
        origin = CGVector(dx: topics.frame.midX - web.frame.minX - p.mark[0], dy: topics.frame.midY - web.frame.minY - p.mark[1])
        note(abs(origin.dx) < 3 && origin.dy >= 0 && origin.dy < 90, "the page begins at \(origin.dx), \(origin.dy)")
    }

    private func point(_ web: XCUIElement, _ p: [Double]) -> XCUICoordinate {
        web.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: p[0] + origin.dx, dy: p[1] + origin.dy))
    }

    /// A quick stroke, as a thumb that goes on to the next card.
    private func flick(_ web: XCUIElement, from: [Double], by dy: Double) {
        point(web, from).press(forDuration: 0, thenDragTo: point(web, [from[0] + 4, from[1] + dy]), withVelocity: 1800, thenHoldForDuration: 0)
    }

    func testEveryDrawingUnderAFinger() throws {
        guard let page = env["FEED_PAGE"], !page.isEmpty else { throw XCTSkip("no page of clips was given") }
        let app = try launch(["LUGIPOD_FEED_PAGE": page])
        let web = app.webViews.firstMatch
        findOrigin(app, web)
        let height = probe(app)?.tall ?? Double(web.frame.height)
        var played = Set<String>()
        for _ in 0..<20 {
            guard let start = wait(app, 12, until: { abs($0.card - $0.card.rounded()) < 0.02 && !$0.title.isEmpty && !played.contains($0.title) }), !start.title.isEmpty else { break }
            let name = start.title
            guard played.insert(name).inserted else { break }
            // the card it is, and not the card it should be by count
            let n = Int(start.card.rounded())
            var swiped = false
            var asked = Set<Int>()
            var dragged = Set<Int>()
            for _ in 0..<45 {
                guard let p = probe(app) else { continue }
                if p.ended { break }
                if !p.options.isEmpty {
                    let k = (0..<p.options.count).first { $0 != p.right } ?? 0
                    usleep(700_000)      // the answers come in one after the other
                    guard let q = probe(app), q.options.count == p.options.count else { continue }
                    if asked.isEmpty { shoot(String(format: "h%02d-asks", n)) }
                    point(web, q.options[k]).tap()
                    let after = wait(app) { $0.answers > p.answers }
                    note((after?.answers ?? 0) > p.answers, "\(name): an answer of moment \(p.beat + 1) can be tapped")
                    asked.insert(p.beat)
                    continue
                }
                if p.hold != nil {
                    usleep(1_500_000)    // what is still moving to its place is not something to aim at
                    guard let q = probe(app), let hold = q.hold else { continue }
                    if !swiped {
                        swiped = true
                        flick(web, from: hold, by: hold[1] > height / 2 ? -280 : -200)
                        let on = wait(app, 4) { abs($0.card - Double(n + 1)) < 0.02 }
                        note(abs((on?.card ?? -1) - Double(n + 1)) < 0.02, "\(name): a swipe that starts on the drawing goes to the next card")
                        if abs((on?.card ?? -1) - Double(n)) > 0.02 {
                            flick(web, from: [Double(web.frame.width) / 2, height * 0.3], by: 300)
                            let back = wait(app, 4) { abs($0.card - Double(n)) < 0.02 }
                            note(abs((back?.card ?? -1) - Double(n)) < 0.02, "\(name): and back")
                        }
                        continue
                    }
                    // a few places on the way are enough for a straight pull; the last one is where it should end
                    let step = max(1, q.to.count / 5)
                    var places = stride(from: step, to: q.to.count, by: step).map { q.to[$0] }
                    if let last = q.to.last, places.last != last { places.append(last) }
                    for (i, to) in places.enumerated() {
                        guard let now = probe(app), now.beat == q.beat, let from = now.hold else { break }
                        // held anywhere: from the last place, so that it goes on from there
                        let anywhere = from == q.to[0]
                        point(web, anywhere && i > 0 ? places[i - 1] : from).press(forDuration: 0.12, thenDragTo: point(web, to), withVelocity: 260, thenHoldForDuration: 0.1)
                        if i == 0 && !dragged.contains(q.beat) { shoot(String(format: "h%02d-drag%d", n, q.beat + 1)) }
                    }
                    let after = probe(app)
                    note(abs((after?.card ?? -1) - Double(n)) < 0.02, "\(name): and the feed stayed where it was")
                    dragged.insert(q.beat)
                    if probe(app)?.beat == q.beat { point(web, [30, height - 24]).tap(); usleep(300_000) }
                    continue
                }
                // on to the next moment, as a student who has read it
                point(web, [30, height * 0.3]).tap()
                usleep(350_000)
            }
            note(!asked.isEmpty, "\(name): asked \(asked.count) times")
            if start.drags { note(!dragged.isEmpty, "\(name): dragged \(dragged.count) times") }
            flick(web, from: [Double(web.frame.width) / 2, height * 0.3], by: -230)
            // what was dragged is told to the server when the card is left
            if !dragged.isEmpty {
                let told = wait(app, 6) { $0.hands > start.hands }
                note((told?.hands ?? 0) > start.hands, "\(name): the drawing moved, and it was told: \((told?.hands ?? 0) - start.hands) pulls")
            }
        }
        note(log.count > 8, "\(log.count) checks were made")
        XCTAssertEqual(app.state, .runningForeground)
    }

    // MARK: - the live feed, from the server

    /// A clip that is live, opened by its link: two answers and a drag inside it. Then on, until the feed brings a question, and an answer.
    func testTheLiveFeedAnswersAndDrags() throws {
        let app = try launch()
        let web = app.webViews.firstMatch
        let size = web.frame.size
        let at = { (x: Double, y: Double) in web.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
        /// what lies in the lower part of the page and is wide enough to be an answer
        let answers = { () -> [XCUIElement] in
            app.webViews.buttons.allElementsBoundByIndex.filter { b in
                let f = b.frame
                return f.width > 70 && f.height > 36 && f.midY > size.height * 0.45 && f.midY < size.height && f.minX >= 0 && b.isEnabled && b.label != "הלאה"
            }
        }
        app.open(URL(string: "lugipod://feed?clip=b128eb12-c3be-4d90-bf29-fc07588fe5d4")!)
        sleep(3)
        shoot("l01-opened")
        // on, moment by moment, until it asks
        var first = answers()
        for _ in 0..<4 where first.count < 2 { at(0.08, 0.3).tap(); usleep(900_000); first = answers() }
        shoot("l02-asks")
        // answers stand together and look alike; a lone wide button is something else
        let choicesInClip = first.filter { one in first.filter { abs($0.frame.height - one.frame.height) < 2 && $0.frame.height < 160 }.count >= 2 }
        for b in first { log.append("      \(b.label.prefix(30)) \(b.frame)") }
        note(choicesInClip.count >= 2, "live clip: \(choicesInClip.count) answers on the page")
        let pressed = choicesInClip.first(where: { $0.label.contains("4") }) ?? choicesInClip.first
        if let one = pressed {
            at((one.frame.midX - web.frame.minX) / size.width, (one.frame.midY - web.frame.minY) / size.height).tap()
            usleep(500_000)
            shoot("l03-answered")
        }
        sleep(7)
        at(0.08, 0.3).tap(); sleep(2)
        shoot("l04-drag-before")
        at(0.67, 0.55).press(forDuration: 0.12, thenDragTo: at(0.15, 0.55), withVelocity: 300, thenHoldForDuration: 0.1)
        shoot("l05-drag-left")
        at(0.15, 0.55).press(forDuration: 0.12, thenDragTo: at(0.85, 0.55), withVelocity: 300, thenHoldForDuration: 0.1)
        shoot("l06-drag-right")
        var question = false
        let dontKnow = app.webViews.buttons["עוד לא יודע/ת"].firstMatch
        for _ in 0..<9 {
            at(0.5, 0.3).press(forDuration: 0, thenDragTo: at(0.5, 0.02), withVelocity: 1800, thenHoldForDuration: 0)
            sleep(3)
            if dontKnow.exists && dontKnow.isHittable { question = true; break }
        }
        note(question, "the feed brought a question")
        shoot("l07-question")
        guard question else { return }
        sleep(6)      // the time to read it
        let choices = app.webViews.buttons.allElementsBoundByIndex.filter { $0.frame.width > 100 && $0.frame.height > 40 && $0.frame.midY < dontKnow.frame.minY && $0.frame.midY > 100 && $0.isEnabled }
        note(choices.count >= 2, "\(choices.count) choices can be pressed")
        choices.first?.tap()
        let on = app.webViews.buttons.matching(NSPredicate(format: "label CONTAINS 'הלאה' OR label CONTAINS 'לקליפ'")).firstMatch
        note(on.waitForExistence(timeout: 12), "the answer was checked")
        sleep(1)
        shoot("l08-verdict")
        if on.isHittable { on.tap(); sleep(3) }
        shoot("l09-on")
        XCTAssertEqual(app.state, .runningForeground)
    }
}
