import XCTest

/// What the pages show, against `scripts/mock-server.py`, in the language of the run
/// (`TEST_RUNNER_ANTRESOL_TEST_LANGUAGE`): a section and the profile are named once, an album's buttons fit,
/// Search starts at the page's margin and a card's title is read once. With `SHOTS_DIR`
/// (`TEST_RUNNER_SHOTS_DIR`) each page is also saved as `<SHOTS_DIR>/<language>-<name>.png`.
final class LookGuardTests: XCTestCase {
    private let server = ProcessInfo.processInfo.environment["ANTRESOL_MOCK_SERVER"] ?? "127.0.0.1:8421"
    private let language = ProcessInfo.processInfo.environment["ANTRESOL_TEST_LANGUAGE"] ?? "en"
    private let shotsDir = ProcessInfo.processInfo.environment["SHOTS_DIR"] ?? ""
    private let remote = XCUIRemote.shared
    private let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = true
    }

    /// Music is listened to, and the header's buttons fit beside the cover in either language.
    func testAlbumAndArtistHeaders() {
        signIn()
        openMusic()
        // from «Shuffle All» down to the newest album
        let album = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Sample Record")).firstMatch
        XCTAssertTrue(moveFocus(.down, to: album, limit: 3), "focus: \(focusedLabel)")
        remote.press(.select)
        XCTAssertTrue(app.buttons[tr("Shuffle")].waitForExistence(timeout: 20), "no album page: \(focusedLabel)")
        look("album")
        XCTAssertTrue(app.buttons[tr("Listen")].exists, "the album's main button does not say «\(tr("Listen"))»")
        assertInsideMargins([tr("Shuffle"), tr("Add to Favorites"), tr("Add to Playlist"), tr("Go to Artist")])

        XCTAssertTrue(moveFocus(.right, to: app.buttons[tr("Go to Artist")], limit: 6), "focus: \(focusedLabel)")
        remote.press(.select)
        XCTAssertTrue(app.buttons[tr("Add to Playlist")].waitForNonExistence(timeout: 20), "no artist page")
        look("artist")
        XCTAssertTrue(app.buttons[tr("Listen")].exists, "the artist's main button does not say «\(tr("Listen"))»")
        // the artist of the sample is a favourite already or not: the button says which
        assertInsideMargins([tr("Shuffle"), app.buttons[tr("Favorite")].exists ? tr("Favorite") : tr("Add to Favorites")])
    }

    /// Under the system sidebar the pages do not repeat the section's name, and the open sidebar names the
    /// profile once; Search starts at the page's margin.
    func testSections() {
        signIn()
        XCTAssertTrue(openSection(tr("Movies"), showing: app.buttons[tr("Recently Added")]), "no Movies: \(focusedLabel)")
        remote.press(.down)
        waitForStillScreen()
        look("movies")
        XCTAssertEqual(largeTitles(tr("Movies")), 0, "Movies names itself under the sidebar's chip")
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Big Buck Demo")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "no card")
        XCTAssertEqual(card.label.components(separatedBy: "Big Buck Demo").count - 1, 1, "read as «\(card.label)»")

        XCTAssertTrue(enterSidebar(), "no sidebar: \(focusedLabel)")
        waitForStillScreen()
        look("sidebar")
        // one row of the sidebar carries the profile's name: the entry that opens «Who's watching?»
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Kiddo"))
            .allElementsBoundByIndex.map(\.frame).filter { $0.width > 0 && $0.minX < 600 }
        let lines = rows.map(\.midY).sorted().reduce(into: [CGFloat]()) { lines, y in
            if lines.last.map({ y - $0 > 40 }) ?? true { lines.append(y) }
        }
        XCTAssertEqual(lines.count, 1, "the profile is named at \(lines)")

        XCTAssertTrue(openSection(tr("TV"), showing: app.buttons[tr("Guide")]), "no TV: \(focusedLabel)")
        waitForStillScreen()
        look("tv")
        XCTAssertEqual(largeTitles(tr("TV")), 0, "TV names itself under the sidebar's chip")
        if moveFocus(.up, to: app.buttons[tr("Guide")], limit: 2) || moveFocus(.right, to: app.buttons[tr("Guide")], limit: 3)
            || moveFocus(.left, to: app.buttons[tr("Guide")], limit: 3) {
            remote.press(.select)
            waitForStillScreen()
            look("guide")
        }

        XCTAssertTrue(openSection(tr("Shows"), showing: app.buttons[tr("Recently Added")]), "no Shows: \(focusedLabel)")
        waitForStillScreen()
        look("shows")

        XCTAssertTrue(openSection(tr("Music"), showing: app.buttons[tr("Listen Now")]), "no Music: \(focusedLabel)")
        waitForStillScreen()
        look("music")
        XCTAssertEqual(largeTitles(tr("Music")), 0, "Music names itself under the sidebar's chip")
        openPane("Playlists")
        look("playlists")
        restoreListenNow()

        XCTAssertTrue(openSection(tr("Search"), showing: app.searchFields.firstMatch), "no Search: \(focusedLabel)")
        waitForStillScreen()
        look("search")
        let tile = app.buttons.matching(NSPredicate(format: "label == %@", tr("Movies")))
            .allElementsBoundByIndex.first { $0.frame.width < 300 && $0.frame.height > 140 }
        XCTAssertEqual(tile?.frame.minX ?? -1, 80, accuracy: 1, "«Browse» does not start at the margin")
    }

    /// A playlist's header buttons fit, and its main one says «Listen».
    func testPlaylistHeader() {
        signIn()
        openMusic()
        openPane("Playlists")
        // past «New Playlist» to the sample one
        let sample = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Renamed Mix")).firstMatch
        XCTAssertTrue(moveFocus(.down, to: sample, limit: 3), "focus: \(focusedLabel)")
        remote.press(.select)
        let rename = app.buttons[tr("Rename")]
        _ = rename.waitForExistence(timeout: 15)
        XCTAssertTrue(rename.exists, "no playlist page: \(focusedLabel)")
        waitForStillScreen()
        look("playlist")
        XCTAssertTrue(app.buttons[tr("Listen")].exists, "the playlist's main button does not say «\(tr("Listen"))»")
        assertInsideMargins([tr("Shuffle"), tr("Rename"), tr("Delete")])
        remote.press(.menu)
        waitForStillScreen()
        // from the sample playlist's card up to «New Playlist», then on to the pill
        remote.press(.up)
        waitForStillScreen(timeout: 1)
        restoreListenNow()
    }

    /// A show's page: its episodes.
    func testSeriesPage() {
        signIn(opening: 2)
        XCTAssertTrue(app.buttons[tr("Watchlist")].waitForExistence(timeout: 20), "no show page")
        waitForStillScreen()
        intoPage()
        for _ in 0..<2 {
            remote.press(.down)
            waitForStillScreen()
        }
        look("series-episodes")
        // an episode's card is named by its title, once
        let episode = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "Episode 1", tr("Downloaded"))).firstMatch
        XCTAssertTrue(episode.exists, "no card that reads «Episode 1» first")
        if episode.exists {
            XCTAssertEqual(episode.label.components(separatedBy: "Episode 1").count - 1, 1, "read as «\(episode.label)»")
        }
    }

    /// The top tab bar (tvOS 17) names no section under it: the pages keep their large titles.
    func testTheTopTabBarShellKeepsTheTitles() {
        signIn(arguments: ["-AntresolTopTabBar", "YES"])
        let movies = app.buttons[tr("Movies")].firstMatch
        XCTAssertTrue(moveFocus(.up, to: movies, limit: 4) || moveFocus(.right, to: movies, limit: 6)
            || moveFocus(.left, to: movies, limit: 6), "focus: \(focusedLabel)")
        XCTAssertTrue(app.buttons[tr("Recently Added")].waitForExistence(timeout: 15), "no Movies")
        waitForStillScreen()
        look("movies-top-tabs")
        XCTAssertEqual(largeTitles(tr("Movies")), 1)
    }

    /// In a segmented pill white is the focus alone: the selected segment is a grey fill until the focus is on it.
    func testSegmentedPillSelectionIsQuieterThanFocus() throws {
        signIn()
        XCTAssertTrue(openSection(tr("Movies"), showing: app.buttons[tr("Recently Added")]), "no Movies: \(focusedLabel)")
        intoPage()
        let selected = app.buttons[tr("Recently Added")], other = app.buttons[tr("By Title")]
        remote.press(.up)
        waitForStillScreen(timeout: 1)
        XCTAssertTrue(moveFocus(.right, to: other, limit: 4), "focus: \(focusedLabel)")
        look("pill-focus-beside-selection")
        XCTAssertGreaterThan(try plateBrightness(other), 0.85, "the focused segment is not white")
        XCTAssertLessThan(try plateBrightness(selected), 0.6, "the selected segment looks focused")

        XCTAssertTrue(moveFocus(.left, to: selected, limit: 3), "focus: \(focusedLabel)")
        look("pill-focus-on-selection")
        XCTAssertGreaterThan(try plateBrightness(selected), 0.85, "the focus on the selected segment is not white")

        remote.press(.down)
        waitForStillScreen()
        look("pill-selection-alone")
        let alone = try plateBrightness(selected)
        XCTAssertLessThan(alone, 0.6, "the selected segment stays white without the focus")
        XCTAssertGreaterThan(alone, try plateBrightness(other) + 0.08, "the selected segment is not marked")
    }

    // MARK: helpers

    /// A fresh session as the mock's kid (no password), with the page of item `id` opened by its link.
    private func signIn(opening id: Int? = nil, arguments: [String] = []) {
        app.launchArguments = ["-AntresolResetSession", "YES", "-AntresolServerURL", server, "-AntresolNoDiscovery", "YES",
                               "-AppleLanguages", "(\(language))", "-tv.mode", "channels", "-tv.filter", "all"] + arguments
        if let id { app.launchArguments += ["-AntresolOpenURL", "antresol://item/\(id)"] }
        app.launch()
        XCTAssertTrue(app.staticTexts[tr("Who's watching?")].waitForExistence(timeout: 30), "no profile picker")
        waitForStillScreen()
        remote.press(.right)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts[tr("Who's watching?")].waitForNonExistence(timeout: 30), "still on the picker")
        if id == nil {
            XCTAssertTrue(app.buttons[tr("Details")].waitForExistence(timeout: 30), "no Home")
        }
        waitForStillScreen()
    }

    /// The Music section, with the focus on the page («Shuffle All»).
    private func openMusic() {
        XCTAssertTrue(openSection(tr("Music"), showing: app.buttons[tr("Listen Now")]), "no Music: \(focusedLabel)")
        waitForStillScreen()
        // the pane is kept from the last run
        openPane("Listen Now")
    }

    /// The focus may stay in the sidebar after a section is chosen.
    private func intoPage() {
        if focused.exists && focused.frame.minX < 1 {
            remote.press(.right)
            waitForStillScreen(timeout: 2)
        }
    }

    /// From the Music page's first button up to the section pill, and along it to the pane `key`.
    private func openPane(_ key: String) {
        intoPage()
        let pane = app.buttons[tr(key)]
        remote.press(.up)
        waitForStillScreen(timeout: 1)
        XCTAssertTrue(moveFocus(.left, to: pane, limit: 7) || moveFocus(.right, to: pane, limit: 7), "focus: \(focusedLabel)")
        remote.press(.select)
        waitForStillScreen()
    }

    /// The app remembers Music's pane, and other tests of the run start from «Listen Now».
    private func restoreListenNow() {
        openPane("Listen Now")
        XCTAssertTrue(app.buttons[tr("Shuffle All")].waitForExistence(timeout: 10), "«Listen Now» is not back: \(focusedLabel)")
    }

    private func assertInsideMargins(_ labels: [String], file: StaticString = #filePath, line: UInt = #line) {
        for label in labels {
            let button = app.buttons[label]
            XCTAssertTrue(button.exists, "no «\(label)»", file: file, line: line)
            if button.exists {
                XCTAssertLessThanOrEqual(button.frame.maxX, 1840, "«\(label)» runs past the margin", file: file, line: line)
            }
        }
    }

    /// The page titles that read `name` (64 pt: taller than the sidebar's chip or a tab).
    private func largeTitles(_ name: String) -> Int {
        app.staticTexts.matching(NSPredicate(format: "label == %@", name))
            .allElementsBoundByIndex.filter { $0.frame.height >= 60 }.count
    }

    /// How light the plate of a segment is (0 black … 1 white): one pixel of it, above its words (the plate is
    /// 60 points tall; a point beside the words may land on a letter).
    private func plateBrightness(_ element: XCUIElement) throws -> Double {
        let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        let scale = CGFloat(image.width) / app.windows.firstMatch.frame.width
        let frame = element.frame
        let spot = CGRect(x: (frame.midX * scale).rounded(), y: ((frame.midY - 22) * scale).rounded(), width: 1, height: 1)
        let pixel = try XCTUnwrap(image.cropping(to: spot))
        var rgba = [UInt8](repeating: 0, count: 4)
        try rgba.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return (Double(rgba[0]) + Double(rgba[1]) + Double(rgba[2])) / (3 * 255)
    }

    private var focused: XCUIElement {
        app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
    }

    private var focusedLabel: String {
        focused.exists ? "\(focused.label) \(focused.frame)" : "none"
    }

    /// Focus on an entry of the sidebar (a row that starts at the screen's edge).
    private func enterSidebar() -> Bool {
        func inSidebar() -> Bool { focused.exists && focused.frame.minX < 1 && focused.frame.width < 600 && focused.frame.height < 150 }
        for _ in 0..<8 where !inSidebar() {
            remote.press(.left)
            waitForStillScreen(timeout: 1)
        }
        return inSidebar()
    }

    private func openSection(_ title: String, showing marker: XCUIElement) -> Bool {
        for _ in 0..<4 {
            guard enterSidebar() else {
                // a page scrolled down keeps the sidebar away: Menu takes it back
                remote.press(.menu)
                waitForStillScreen(timeout: 2)
                continue
            }
            let entries = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).allElementsBoundByIndex
            guard let entry = entries.first(where: { $0.frame.minX < 1 && $0.frame.width < 600 }) else { continue }
            for _ in 0..<12 {
                let delta = entry.frame.midY - focused.frame.midY
                if abs(delta) < 4 { break }
                remote.press(delta > 0 ? .down : .up)
                waitForStillScreen(timeout: 1)
            }
            guard abs(entry.frame.midY - focused.frame.midY) < 4 else { continue }
            remote.press(.select)
            if marker.waitForExistence(timeout: 15) { return true }
        }
        return false
    }

    @discardableResult
    private func moveFocus(_ direction: XCUIRemote.Button, to element: XCUIElement, limit: Int) -> Bool {
        for _ in 0..<limit {
            if element.exists && element.hasFocus { return true }
            remote.press(direction)
            waitForStillScreen(timeout: 1)
        }
        return element.exists && element.hasFocus
    }

    /// The app's own string for `key` in the language the run is in (the key itself in English).
    private func tr(_ key: String) -> String {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("AntresolTV/Resources/\(language).lproj/Localizable.strings").path
        return (NSDictionary(contentsOfFile: path) as? [String: String])?[key] ?? key
    }

    private func look(_ name: String) {
        waitForStillScreen()
        if !shotsDir.isEmpty {
            try? FileManager.default.createDirectory(atPath: shotsDir, withIntermediateDirectories: true)
            let png = XCUIScreen.main.screenshot().pngRepresentation
            try? png.write(to: URL(fileURLWithPath: shotsDir).appendingPathComponent("\(language)-\(name).png"))
        }
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
