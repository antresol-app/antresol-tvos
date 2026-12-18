import XCTest

/// A title's logo in place of its name: on the Home hero, on a film's and a show's page, and the words for a
/// title without one, with one that does not load, and while one is still loading. Against
/// `scripts/mock-server.py --logos` (the film 19 and the series 2 have a logo, the clip 22 has none, the film 1's
/// does not load, the film 26's is slow) with `TEST_RUNNER_ANTRESOL_MOCK_LOGOS` set; they skip themselves otherwise.
/// `TEST_RUNNER_SHOTS_DIR` also gets the pictures as PNG.
final class TitleLogoUITests: XCTestCase {
    private let server = ProcessInfo.processInfo.environment["ANTRESOL_MOCK_SERVER"] ?? "127.0.0.1:8421"
    private let remote = XCUIRemote.shared
    private let shotsDir = ProcessInfo.processInfo.environment["SHOTS_DIR"] ?? ""
    private var app = XCUIApplication()

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ANTRESOL_MOCK_LOGOS"] != nil,
                          "needs scripts/mock-server.py --logos and ANTRESOL_MOCK_LOGOS")
        // A press after a failed step would land on whatever has focus: stop at the first failure.
        continueAfterFailure = false
    }

    /// The logo (an element with the title as its label) and the words of a title: one or the other.
    private var logo: XCUIElement { app.descendants(matching: .any)["title.logo"] }
    /// The same while the logo loads (its box is held, the words stand in it).
    private var loadingLogo: XCUIElement { app.descendants(matching: .any)["title.logo.loading"] }

    func testTheHeroDrawsTheLogoOfAFilmAndAShowAndTheWordsOfAClip() {
        open()
        // Right enters the hero (stops its 8-second turning): Play, then the round buttons.
        remote.press(.right)
        pause(1)
        XCTAssertTrue(moveFocus(.right, to: app.buttons["Next"], limit: 4), "focus cannot reach Next: \(focusedLabel)")

        // 1: the film, a wide logo
        XCTAssertTrue(logo.waitForExistence(timeout: 20), "no logo on the hero of the film: \(hierarchy("Big Buck"))")
        XCTAssertEqual(logo.label, "Big Buck Demo", "the logo is labelled with the title")
        pause(2)
        snapshot("01-hero-film-logo")

        // 2: the show, a stacked logo (the box is held by its height)
        remote.press(.select)
        pause(3)
        XCTAssertTrue(logo.exists, "no logo on the hero of the show")
        XCTAssertEqual(logo.label, "Test Show")
        snapshot("02-hero-show-logo")

        // 3: the clip has none: its name as words, exactly as before
        remote.press(.select)
        pause(3)
        XCTAssertFalse(logo.exists, "a logo on the hero of a title that has none")
        XCTAssertTrue(app.staticTexts["Plain Clip"].exists, "the clip's name is not there as words: \(hierarchy("Plain Clip"))")
        snapshot("03-hero-clip-words")
    }

    /// The film 1's logo answers 404: its name stays as words, and the box held for the logo is let go.
    func testALogoThatDoesNotLoadLeavesTheWords() {
        open()
        enterHero(pages: 3)
        XCTAssertTrue(app.staticTexts["Test Film"].waitForExistence(timeout: 10), "the name is not on the hero as words: \(hierarchy("Test Film"))")
        pause(4)
        XCTAssertFalse(logo.exists, "a logo that cannot load is on screen")
        XCTAssertTrue(app.staticTexts["Test Film"].exists, "the name left with the logo that did not load")
        snapshot("07-hero-logo-failed-words")
    }

    /// The film 26's logo takes 6 s to arrive: until then its name stands in the logo's box, and when the logo comes
    /// nothing on the hero moves (the meta line, the buttons).
    func testWhileALogoLoadsItsNameHoldsTheBoxAndNothingMovesWhenItArrives() {
        open()
        enterHero(pages: 4)
        XCTAssertTrue(loadingLogo.waitForExistence(timeout: 3), "no name while the logo loads: \(hierarchy("Hevc"))")
        XCTAssertEqual(loadingLogo.label, "Hevc Demo")
        XCTAssertFalse(logo.exists, "the logo is there already (the server was to keep it 6 s)")
        let meta = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Movie ·")).firstMatch
        let details = app.buttons["Details"]
        XCTAssertTrue(meta.exists && details.exists)
        let metaBefore = meta.frame, detailsBefore = details.frame
        snapshot("08-hero-logo-loading-words")

        XCTAssertTrue(logo.waitForExistence(timeout: 20), "the logo never came")
        pause(2)
        XCTAssertEqual(logo.label, "Hevc Demo")
        XCTAssertFalse(loadingLogo.exists)
        snapshot("09-hero-logo-arrived")
        XCTAssertEqual(meta.frame.minY, metaBefore.minY, accuracy: 0.5, "the meta line moved when the logo arrived")
        XCTAssertEqual(details.frame.minY, detailsBefore.minY, accuracy: 0.5, "the buttons moved when the logo arrived")
    }

    func testAFilmsPageDrawsItsLogoBeneathTheEyebrow() {
        open()
        // the film's page by the hero's Details
        remote.press(.right)
        pause(1)
        XCTAssertTrue(moveFocus(.right, to: app.buttons["Details"], limit: 3), "focus cannot reach Details: \(focusedLabel)")
        remote.press(.select)
        XCTAssertTrue(logo.waitForExistence(timeout: 30), "no logo on the film's page: \(hierarchy("Big Buck"))")
        XCTAssertEqual(logo.label, "Big Buck Demo")
        pause(3)
        snapshot("04-film-page-logo")
    }

    func testAShowsPageDrawsItsStackedLogo() {
        open(link: "antresol://item/2")
        XCTAssertTrue(logo.waitForExistence(timeout: 30), "no logo on the show's page: \(hierarchy("Test Show"))")
        XCTAssertEqual(logo.label, "Test Show")
        enterPage()
        pause(3)
        snapshot("05-show-page-logo")
    }

    func testAClipsPageDrawsItsNameAsWords() {
        open(link: "antresol://item/22")
        XCTAssertTrue(app.staticTexts["Plain Clip"].waitForExistence(timeout: 30), "no clip page: \(hierarchy("Plain Clip"))")
        pause(3)
        XCTAssertFalse(logo.exists, "a logo on the page of a title that has none")
        enterPage()
        pause(2)
        snapshot("06-clip-page-words")
    }

    // MARK: Helpers

    /// A fresh session as the passwordless second profile: on Home, or on the page `link` opens.
    private func open(link: String? = nil) {
        app = XCUIApplication()
        app.launchArguments += (link.map { ["-AntresolOpenURL", $0] } ?? [])
            + ["-AntresolResetSession", "YES", "-AntresolServerURL", server, "-AppleLanguages", "(en)"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Who's watching?"].waitForExistence(timeout: 30))
        sleep(2)
        remote.press(.right)
        remote.press(.select)
        if link == nil {
            XCTAssertTrue(app.buttons["Details"].waitForExistence(timeout: 30))
            sleep(3)
        }
    }

    /// Into the hero (which stops its turning), then `pages` presses of its Next button.
    private func enterHero(pages: Int) {
        remote.press(.right)
        pause(1)
        XCTAssertTrue(moveFocus(.right, to: app.buttons["Next"], limit: 4), "focus cannot reach Next: \(focusedLabel)")
        for _ in 0..<pages {
            remote.press(.select)
            pause(1)
        }
    }

    /// A page opened by a link starts with the focus in the sidebar (open over the page): Right until it is on the page.
    private func enterPage() {
        let focused = app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
        for _ in 0..<3 where !focused.exists || focused.frame.minX < 20 {
            remote.press(.right)
            sleep(1)
        }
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

    /// The screen as an attachment, and as `tv-logo-<name>.png` in `SHOTS_DIR`.
    private func snapshot(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard !shotsDir.isEmpty else { return }
        try? FileManager.default.createDirectory(atPath: shotsDir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: URL(fileURLWithPath: shotsDir).appendingPathComponent("tv-logo-\(name).png"))
    }
}
