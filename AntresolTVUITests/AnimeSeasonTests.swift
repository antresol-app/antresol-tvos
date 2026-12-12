import XCTest

/// An anime's own seasons on a show's page: the «View» pill above the season pill, reached and
/// picked with the remote like the season pill, «As Released» (the default) and «As on TMDB», the
/// episode cards numbered by their place in the season with TMDB's number beside, and the choice
/// kept for the title. Against `scripts/mock-server.py --anime` (the library's series 2 comes with
/// two seasons of its own over TMDB's season 1) with `TEST_RUNNER_ANTRESOL_MOCK_ANIME` set; they
/// skip themselves otherwise.
final class AnimeSeasonUITests: XCTestCase {
    private let server = ProcessInfo.processInfo.environment["ANTRESOL_MOCK_SERVER"] ?? "127.0.0.1:8421"
    private let remote = XCUIRemote.shared
    private let shotsDir = ProcessInfo.processInfo.environment["SHOTS_DIR"] ?? ""
    private var app = XCUIApplication()

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ANTRESOL_MOCK_ANIME"] != nil,
                          "needs scripts/mock-server.py --anime and ANTRESOL_MOCK_ANIME")
        // A press after a failed step would land on whatever has focus: stop at the first failure.
        continueAfterFailure = false
    }

    private var asReleased: XCUIElement { app.buttons["As Released"] }
    private var asTMDB: XCUIElement { app.buttons["As on TMDB"] }

    func testTheViewPillIsReachedAndPickedWithTheRemote() {
        open()
        XCTAssertTrue(asReleased.waitForExistence(timeout: 40), "no «View» pill on the page: \(focusedLabel)")
        XCTAssertTrue(asReleased.isSelected, "the default view is «As Released»")
        XCTAssertFalse(asTMDB.isSelected)
        // the anime's two seasons, then TMDB's season 2 that holds none of them
        XCTAssertTrue(app.buttons["Season 1"].exists && app.buttons["Season 2"].exists, "the anime's seasons")
        XCTAssertTrue(app.buttons["Season 2 on TMDB"].exists, "TMDB's season 2 outside them")
        XCTAssertFalse(app.buttons["Season 1 on TMDB"].exists)

        enterPage()
        // Down from the header reaches the «View» pill first, then the season pill, then the cards.
        XCTAssertTrue(moveFocus(.down, to: asReleased, limit: 4), "focus cannot reach the «View» pill: \(focusedLabel)")
        pause(1)
        snapshot("01-view-pill-focused")
        remote.press(.right)
        XCTAssertTrue(waitForFocus(asTMDB), "Right moves within the pill: \(focusedLabel)")
        remote.press(.left)
        XCTAssertTrue(waitForFocus(asReleased))
        remote.press(.down)
        XCTAssertTrue(waitForFocus(app.buttons["Season 1"]), "Down from the «View» pill is the season pill: \(focusedLabel)")
        remote.press(.up)
        XCTAssertTrue(waitForFocus(asReleased), "and Up goes back: \(focusedLabel)")

        // The second season of the anime: «E1 · 3», the first of the season and TMDB's third.
        remote.press(.down)
        XCTAssertTrue(waitForFocus(app.buttons["Season 1"]))
        remote.press(.right)
        XCTAssertTrue(waitForFocus(app.buttons["Season 2"]))
        remote.press(.select)
        pause(2)
        XCTAssertTrue(app.buttons["Season 2"].isSelected)
        let first = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "E1 · 3")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10), "no «E1 · 3» card: \(hierarchy("E1"))")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "E3 · 5")).firstMatch.exists, "the third of the season is TMDB's fifth")
        // The cards in view, the first focused: «E1 · 3» (TMDB's number small beside the first), then back up to the pill.
        XCTAssertTrue(moveFocus(.down, to: first, limit: 2), "Down from the season pill is the first card: \(focusedLabel)")
        pause(1)
        snapshot("02-second-season")
        XCTAssertTrue(moveFocus(.up, to: app.buttons["Season 2"], limit: 2), "focus: \(focusedLabel)")

        // «As on TMDB»: the same episodes in TMDB's seasons, on the season of the episode the page was at.
        XCTAssertTrue(waitForFocus(app.buttons["Season 2"]), "Select leaves the focus on the pill: \(focusedLabel)")
        remote.press(.up)
        XCTAssertTrue(waitForFocus(asReleased) || waitForFocus(asTMDB), "Up from the season pill is the «View» pill: \(focusedLabel)")
        if asReleased.hasFocus { remote.press(.right) }
        XCTAssertTrue(waitForFocus(asTMDB))
        remote.press(.select)
        pause(2)
        XCTAssertTrue(asTMDB.isSelected)
        XCTAssertFalse(asReleased.isSelected)
        XCTAssertFalse(app.buttons["Season 2 on TMDB"].exists)
        XCTAssertTrue(app.buttons["Season 1"].isSelected, "TMDB's season 1 holds the episodes the page was at")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "E1 · 3")).firstMatch.exists, "no second number in TMDB's view")
        snapshot("03-as-on-tmdb")

        // Kept for the title: the page opens in TMDB's view again.
        app.terminate()
        open()
        XCTAssertTrue(asTMDB.waitForExistence(timeout: 40))
        XCTAssertTrue(asTMDB.isSelected, "the choice was not kept for the show")
        enterPage()
        // and back to the default for the next run
        XCTAssertTrue(moveFocus(.down, to: asReleased, limit: 4) || asTMDB.hasFocus, "focus: \(focusedLabel)")
        if asTMDB.hasFocus { remote.press(.left) }
        XCTAssertTrue(waitForFocus(asReleased))
        remote.press(.select)
        pause(2)
        XCTAssertTrue(asReleased.isSelected)
    }

    // MARK: Helpers

    /// A fresh session as the passwordless second profile, on the page of the library's series 2.
    private func open() {
        app = XCUIApplication()
        app.launchArguments += ["-AntresolOpenURL", "antresol://item/2", "-AntresolResetSession", "YES", "-AntresolServerURL", server, "-AppleLanguages", "(en)"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Who's watching?"].waitForExistence(timeout: 30))
        sleep(2)
        remote.press(.right)
        remote.press(.select)
    }

    /// A page opened by a link starts with the focus in the sidebar: Right until it is on the page.
    private func enterPage() {
        let focused = app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
        for _ in 0..<3 where !focused.exists || focused.frame.minX < 20 {
            remote.press(.right)
            sleep(1)
        }
    }

    private func waitForFocus(_ element: XCUIElement, seconds: Int = 5) -> Bool {
        for _ in 0..<(seconds * 2) {
            if element.exists && element.hasFocus { return true }
            usleep(500_000)
        }
        return element.exists && element.hasFocus
    }

    @discardableResult
    private func moveFocus(_ direction: XCUIRemote.Button, to element: XCUIElement, limit: Int) -> Bool {
        for _ in 0..<limit {
            if element.exists && element.hasFocus { return true }
            remote.press(direction)
            sleep(1)
        }
        return element.exists && element.hasFocus
    }

    private var focusedLabel: String {
        let focused = app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
        return focused.exists ? "\(focused.label) \(focused.frame)" : "none"
    }

    private func hierarchy(_ text: String) -> String {
        app.debugDescription.split(separator: "\n").filter { $0.contains(text) }.joined(separator: " | ")
    }

    private func pause(_ seconds: UInt32) {
        sleep(seconds)
    }

    /// The screen as an attachment, and as `tv-anime-<name>.png` in `SHOTS_DIR`.
    private func snapshot(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard !shotsDir.isEmpty else { return }
        try? FileManager.default.createDirectory(atPath: shotsDir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: URL(fileURLWithPath: shotsDir).appendingPathComponent("tv-anime-\(name).png"))
    }
}
