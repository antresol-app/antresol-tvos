import XCTest

/// An addon's own catalogue beside the library, and the offers on the page of a title the library lacks: in English
/// and in Russian. Against `scripts/mock-server.py --addons --offers --catalog` with `TEST_RUNNER_ANTRESOL_MOCK_OFFERS`
/// set; they skip themselves otherwise. `TEST_RUNNER_SHOTS_DIR` also gets the pictures as PNG.
final class OffersUITests: XCTestCase {
    private let server = ProcessInfo.processInfo.environment["ANTRESOL_MOCK_SERVER"] ?? "127.0.0.1:8421"
    private let remote = XCUIRemote.shared
    private let shotsDir = ProcessInfo.processInfo.environment["SHOTS_DIR"] ?? ""
    private var app = XCUIApplication()
    private var language = "en"

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ANTRESOL_MOCK_OFFERS"] != nil,
                          "needs scripts/mock-server.py --addons --offers --catalog and ANTRESOL_MOCK_OFFERS")
        // A press after a failed step would land on whatever has focus: stop at the first failure.
        continueAfterFailure = false
    }

    func testTheCatalogueAndTheOffers() {
        walkThrough()
    }

    func testTheCatalogueAndTheOffersInRussian() {
        language = "ru"
        walkThrough()
    }

    private func walkThrough() {
        signIn()
        let provider = language == "ru" ? "Провайдер" : "Provider"
        let cards = app.buttons.matching(identifier: "catalog.card")
        let play = app.buttons["way-play"]

        XCTAssertTrue(openSection(tr("Movies"), showing: app.buttons[provider]), "no switch on Movies: \(focusedLabel)")
        sleep(2)
        walk(to: app.buttons[provider])
        remote.press(.select)
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 20), "no catalogue grid")
        sleep(3)
        XCTAssertTrue(app.buttons["catalog.genre"].exists, "no genre pill")
        XCTAssertTrue(app.buttons["catalog.sort"].exists, "no sort pill")
        snapshot("01-catalog-grid")

        // a title the server knows: its page, with a plain «Play»
        walk(to: cards.element(boundBy: 0))
        snapshot("02-catalog-focus")
        // Up from the grid, along the switch and the pills, and Down back into the grid from each
        let library = app.buttons[tr("Library")]
        upToHeader()
        walk(to: library)
        XCTAssertTrue(app.buttons[provider].isSelected && !library.isSelected, "the switch does not say what it shows")
        sleep(1)
        snapshot("02b-switch-focus")
        downToGrid(cards)
        upToHeader()
        walk(to: library)
        remote.press(.right)
        XCTAssertTrue(waitForFocus(app.buttons[provider], seconds: 5), "Right in the switch: \(focusedLabel)")
        remote.press(.right)
        sleep(1)
        XCTAssertFalse(app.buttons[provider].hasFocus || library.hasFocus, "Right does not leave the switch: \(focusedLabel)")
        downToGrid(cards)
        upToHeader()
        walk(to: cards.element(boundBy: 0))
        remote.press(.select)
        XCTAssertTrue(play.waitForExistence(timeout: 30), "no title page: \(focusedLabel)")
        XCTAssertEqual(play.label, tr("Play"), "Play says more than its word")
        sleep(3)
        snapshot("03-title-offer")
        walk(to: app.buttons["way-menu"])
        remote.press(.select)
        // the system's menu: the best offer first, every offer a row
        XCTAssertTrue(menuRow("4K Dolby Vision").waitForExistence(timeout: 10), "the menu has no offers: \(app.debugDescription.suffix(2500))")
        XCTAssertTrue(menuRow("720p").exists, "the last offer is not there")
        sleep(2)
        snapshot("04-offer-list")
        walk(to: menuRow(tr("Audio & quality…")))
        remote.press(.select)
        XCTAssertTrue(menuRow("Watch here").waitForExistence(timeout: 5), "«Audio & quality…» does not show the ways")
        snapshot("04a-offer-ways")
        for _ in 0..<3 where !play.isHittable || menuRow("4K Dolby Vision").exists || menuRow("Watch here").exists {
            remote.press(.menu)
            _ = menuRow("Watch here").waitForNonExistence(timeout: 3)
        }
        XCTAssertTrue(app.buttons["way-menu"].waitForExistence(timeout: 10), "the menu did not close")
        sleep(2)
        remote.press(.menu)
        XCTAssertTrue(waitForLift(cards.element(boundBy: 0), beside: cards.element(boundBy: 2)), "focus did not come back to the card")
        snapshot("04b-back-on-the-card")

        // a title no entry of the server certainly is: the way's own steps
        remote.press(.right)
        XCTAssertTrue(waitForLift(cards.element(boundBy: 1), beside: cards.element(boundBy: 2)), "Right did not move to the next card")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Quality"].waitForExistence(timeout: 20), "no chooser: \(focusedLabel)")
        sleep(2)
        snapshot("05-catalog-chooser")
        remote.press(.menu)
        XCTAssertTrue(waitForLift(cards.element(boundBy: 1), beside: cards.element(boundBy: 2)), "focus did not come back to the card")

        // further pages (an empty one in between) load under the focus without taking it
        for _ in 0..<5 {
            remote.press(.down)
            sleep(1)
        }
        sleep(2)
        XCTAssertGreaterThan(cards.count, 12, "no further page")
        XCTAssertEqual(cards.allElementsBoundByIndex.filter { $0.frame.width > 250 }.count, 1, "focus left the grid")
        snapshot("06-catalog-further")

        // the sections behind the second pill
        walk(to: app.buttons["catalog.sort"])
        XCTAssertEqual(app.buttons["catalog.sort"].label, language == "ru" ? "Показать" : "Show")
        remote.press(.select)
        sleep(2)
        snapshot("06a-sections-menu")
        remote.press(.menu)
        sleep(2)

        // a genre whose pages bring a couple of titles or none: loaded on until the screen is full, the sign meanwhile
        chooseGenre(language == "ru" ? "Криминальные" : "Crime")
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 20), "no first titles of a thin genre")
        snapshot("06c-genre-still-loading")
        // eighteen titles take seventeen slow pages; the lazy grid makes cards for the two rows on screen
        let filled = expectation(for: NSPredicate(format: "count >= 12"), evaluatedWith: cards)
        wait(for: [filled], timeout: 60)
        sleep(8)
        snapshot("06d-genre-filled")

        // a genre with nothing, then one that fails
        chooseGenre(language == "ru" ? "Документальные" : "Documentary")
        XCTAssertTrue(app.staticTexts[tr("Nothing Found")].waitForExistence(timeout: 20), "no empty state")
        sleep(2)
        snapshot("07-catalog-empty")
        chooseGenre(language == "ru" ? "Вестерны" : "Western")
        XCTAssertTrue(app.buttons[tr("Try Again")].waitForExistence(timeout: 20), "no error state")
        sleep(2)
        snapshot("08-catalog-error")
        chooseGenre(language == "ru" ? "Научная фантастика и фэнтези" : "Science Fiction & Fantasy")
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 20), "no grid of the genre")
        sleep(2)
        snapshot("09-catalog-genre")

        // a show the library lacks and is being watched: «Play» goes on as before, the list is there all the same
        XCTAssertTrue(openSection(tr("Shows"), showing: app.buttons[provider]), "no switch on Shows: \(focusedLabel)")
        sleep(2)
        walk(to: app.buttons[provider])
        remote.press(.select)
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 20), "no catalogue of shows")
        sleep(2)
        walk(to: cards.element(boundBy: 0))
        remote.press(.select)
        XCTAssertTrue(play.waitForExistence(timeout: 30), "no show page: \(focusedLabel)")
        sleep(4)
        snapshot("10-show-in-progress")
        walk(to: app.buttons["way-menu"])
        remote.press(.select)
        XCTAssertTrue(menuRow("4K Dolby Vision").waitForExistence(timeout: 10), "the show's menu has no offers: \(focusedLabel)")
        sleep(2)
        snapshot("11-show-offer-list")
        remote.press(.menu)
        sleep(2)
        remote.press(.menu)
        sleep(2)

        // back to the film: «Play» starts the best offer
        XCTAssertTrue(openSection(tr("Movies"), showing: app.buttons[provider]), "no Movies again: \(focusedLabel)")
        sleep(2)
        walk(to: cards.element(boundBy: 0))
        remote.press(.select)
        XCTAssertTrue(play.waitForExistence(timeout: 30), "no title page again: \(focusedLabel)")
        sleep(3)
        walk(to: play)
        remote.press(.select)
        sleep(8)
        snapshot("12-offer-playing")
    }

    // MARK: Helpers

    /// A fresh session on the mock's second port, the third profile (an adult), on Home.
    private func signIn() {
        app = XCUIApplication()
        let parts = server.split(separator: ":")
        let pairing = "\(parts[0]):\((Int(parts[1]) ?? 8421) + 1)"
        app.launchArguments += ["-AntresolResetSession", "YES", "-AntresolServerURL", pairing, "-AppleLanguages", "(\(language))"]
        app.launch()
        XCTAssertTrue(app.staticTexts[tr("Sign in with your phone")].waitForExistence(timeout: 30), "no QR sign-in screen")
        XCTAssertTrue(waitForFocus(app.buttons[tr("Sign In with the Remote")], seconds: 10), "focus: \(focusedLabel)")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts[tr("Who's watching?")].waitForExistence(timeout: 30))
        sleep(2)
        remote.press(.right)
        remote.press(.right)
        remote.press(.select)
        XCTAssertTrue(app.buttons[tr("Details")].waitForExistence(timeout: 40), "not signed in: \(focusedLabel)")
        sleep(2)
    }

    private func tr(_ key: String) -> String {
        guard language != "en" else { return key }
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("AntresolTV/Resources/\(language).lproj/Localizable.strings").path
        return (NSDictionary(contentsOfFile: path) as? [String: String])?[key] ?? key
    }

    private var focusIsInHeader: Bool {
        let focused = app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
        return focused.exists && focused.frame.midY < 230
    }

    private func upToHeader() {
        remote.press(.up)
        sleep(1)
        XCTAssertTrue(focusIsInHeader, "Up from the grid does not reach the switch and pills: \(focusedLabel)")
    }

    /// One Down from the header lands on a card (the lifted one: the grid reports no focus).
    private func downToGrid(_ cards: XCUIElementQuery) {
        remote.press(.down)
        sleep(1)
        XCTAssertFalse(focusIsInHeader, "Down stays on the switch and pills: \(focusedLabel)")
        XCTAssertEqual(cards.allElementsBoundByIndex.filter { $0.frame.width > 250 }.count, 1, "Down did not reach the grid")
    }

    private func chooseGenre(_ label: String) {
        walk(to: app.buttons["catalog.genre"])
        remote.press(.select)
        sleep(2)
        if label == "Documentary" || label == "Документальные" { snapshot("06b-genre-menu") }
        // a menu's rows are not buttons to accessibility on every system
        let item = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10), "no «\(label)» in the genre menu: \(app.debugDescription.suffix(2500))")
        walk(to: item)
        remote.press(.select)
        sleep(2)
    }

    private func openSection(_ title: String, showing marker: XCUIElement) -> Bool {
        let focused = app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
        func inSidebar() -> Bool { focused.exists && focused.frame.minX < 1 && focused.frame.width < 600 && focused.frame.height < 150 }
        for _ in 0..<2 {
            // a page scrolled down keeps the sidebar away: back to its top first
            for _ in 0..<8 where !inSidebar() {
                remote.press(.left)
                sleep(1)
            }
            let entries = app.buttons.matching(NSPredicate(format: "label == %@", title)).allElementsBoundByIndex
            guard inSidebar(), let entry = entries.first(where: { $0.frame.minX < 1 && $0.frame.width < 600 }) else {
                remote.press(.menu)
                sleep(1)
                continue
            }
            for _ in 0..<12 where inSidebar() {
                let delta = entry.frame.midY - focused.frame.midY
                if abs(delta) < 4 { break }
                remote.press(delta > 0 ? .down : .up)
                sleep(1)
            }
            guard inSidebar(), abs(entry.frame.midY - focused.frame.midY) < 4 else { continue }
            remote.press(.select)
            if marker.waitForExistence(timeout: 20) { return true }
        }
        return false
    }

    /// Moves the focus to `element` by where it is: rows first, then along the row.
    private func walk(to element: XCUIElement) {
        let focused = app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
        for _ in 0..<20 {
            if element.exists && element.hasFocus { return }
            // a menu's pill reports the focus on a wrapper around it: the same place is the same control
            if element.exists && focused.exists
                && element.frame.contains(CGPoint(x: focused.frame.midX, y: focused.frame.midY)) { return }
            guard element.exists, focused.exists else {
                // no focus reported (back on a grid): towards the element
                remote.press(element.exists && element.frame.midY < 540 ? .up : .down)
                sleep(1)
                continue
            }
            let dx = element.frame.midX - focused.frame.midX
            let dy = element.frame.midY - focused.frame.midY
            if abs(dy) > 60 {
                remote.press(dy > 0 ? .down : .up)
            } else {
                remote.press(dx > 0 ? .right : .left)
            }
            sleep(1)
        }
        XCTFail("focus cannot reach \(element): \(focusedLabel)")
    }

    private func waitForFocus(_ element: XCUIElement, seconds: Int) -> Bool {
        for _ in 0..<(seconds * 2) {
            if element.exists && element.hasFocus { return true }
            usleep(500_000)
        }
        return false
    }

    /// Whether `card` is drawn lifted (focused): back on a grid, accessibility reports no focus at all, but the
    /// focused card is larger than a resting one.
    private func waitForLift(_ card: XCUIElement, beside resting: XCUIElement) -> Bool {
        for _ in 0..<20 {
            if card.exists && card.frame.width > resting.frame.width + 4 { return true }
            usleep(500_000)
        }
        return false
    }

    /// A row of an open menu by its first words (a menu's rows are not buttons to accessibility on every system).
    private func menuRow(_ words: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", words)).firstMatch
    }

    private var focusedLabel: String {
        let focused = app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
        return focused.exists ? "\(focused.label) [\(focused.identifier)] \(focused.frame)" : "none"
    }

    /// The screen as an attachment, and as `tv-<language>-<name>.png` in `SHOTS_DIR`.
    private func snapshot(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard !shotsDir.isEmpty else { return }
        try? FileManager.default.createDirectory(atPath: shotsDir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: URL(fileURLWithPath: shotsDir).appendingPathComponent("tv-\(language)-\(name).png"))
    }
}
