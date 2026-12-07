import XCTest

/// The profile entry of the sidebar opens «Кто смотрит?» over the live session, and Settings has its
/// own entry, against `scripts/mock-server.py` (`TEST_RUNNER_ANTRESOL_MOCK_SERVER`; on its main port the
/// first profile has a password and the second is a kid, the one these tests sign in as). A test never
/// presses Select on a control it did not see focused.
final class ProfileSwitchUITests: XCTestCase {
    private let server = ProcessInfo.processInfo.environment["ANTRESOL_MOCK_SERVER"] ?? "127.0.0.1:8421"
    private let language = ProcessInfo.processInfo.environment["ANTRESOL_TEST_LANGUAGE"] ?? "en"
    private let remote = XCUIRemote.shared
    private let app = XCUIApplication()

    override func setUp() {
        // A press after a failed step would land on whatever has focus: stop at the first failure.
        continueAfterFailure = false
    }

    /// The avatar is not a page: it opens the picker, with the session still alive under it, and Cancel is back on the
    /// tab the user was on (Movies, not Home), still the selected entry of the sidebar.
    func testAvatarOpensProfilePicker() {
        signInAsKid()
        XCTAssertTrue(openSidebarEntry(tr("Movies"), showing: app.buttons[tr("Recently Added")]), "no Movies: \(focusedLabel)")
        XCTAssertTrue(openSidebarEntry("Kiddo", prefix: true, showing: app.staticTexts[tr("Who's watching?")]),
                      "the avatar did not open the picker: \(focusedLabel)")
        let cancel = app.buttons[tr("Cancel")]
        XCTAssertTrue(cancel.waitForExistence(timeout: 10), "no Cancel on the picker opened from the avatar")
        XCTAssertFalse(app.buttons[tr("Switch Profile")].exists, "the profile page opened instead of the picker")
        focusCancel()
        XCTAssertTrue(cancel.hasFocus, "focus cannot reach Cancel: \(focusedLabel)")
        remote.press(.select)
        XCTAssertTrue(app.buttons[tr("Recently Added")].waitForExistence(timeout: 20), "Cancel did not return to Movies: \(focusedLabel)")
        XCTAssertFalse(app.staticTexts[tr("Who's watching?")].exists, "the picker is still there")
        XCTAssertFalse(app.buttons[tr("Details")].exists, "Home is shown, not Movies")
        sleep(2)
        snapshot("avatar-cancelled")
        // Left into the sidebar: focus lands on the selected entry, which is Movies, not the avatar's
        for _ in 0..<4 where !(sidebarHasFocus) {
            remote.press(.left)
            sleep(1)
        }
        sleep(1)
        snapshot("avatar-cancelled-sidebar")
        attach("avatar-cancelled-sidebar-tree", app.debugDescription)
        XCTAssertEqual(focusedFrame.midY, app.buttons[tr("Movies")].frame.midY, accuracy: 3,
                       "the sidebar does not mark Movies as the current entry: \(focusedLabel)")
    }

    /// The tvOS 17 shell (`-AntresolTopTabBar`): the top tab bar selects a tab as soon as focus reaches it, so the avatar
    /// is a button outside the tabs. Focus on it opens nothing; only Select does, and Cancel returns to the tab the
    /// user was on.
    func testTopBarAvatarOpensThePickerOnlyOnSelect() {
        signInAsKid(extraArguments: ["-AntresolTopTabBar", "YES"])
        let profile = app.buttons["shell.profile"]
        XCTAssertTrue(profile.waitForExistence(timeout: 10), "no profile button beside the top bar")
        snapshot("top-bar-home")
        attach("top-bar-tree", app.debugDescription)
        // Up into the tab bar, then right over the tabs (each opens as focus rests on it) to the Settings tab and past it.
        var trace = ""
        for _ in 0..<6 where !focusInTopBar {
            remote.press(.up)
            sleep(1)
            trace += "up -> \(focusedLabel)\n"
        }
        XCTAssertTrue(focusInTopBar, "focus did not reach the tab bar: \(focusedLabel)")
        for _ in 0..<12 where !profile.hasFocus {
            // a tab's page may take focus once it has loaded (the TV page does): Up returns to the bar
            remote.press(focusInTopBar ? .right : .up)
            sleep(2)
            trace += "-> \(focusedLabel)\n"
        }
        attach("top-bar-focus-trace", trace)
        XCTAssertTrue(profile.hasFocus, "focus cannot reach the profile button: \(trace)")
        sleep(3)
        snapshot("top-bar-avatar-focused")
        XCTAssertFalse(app.staticTexts[tr("Who's watching?")].exists, "focus on the avatar opened the picker")
        XCTAssertTrue(app.buttons[tr("Switch Profile")].exists, "the Settings tab is not the one shown")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts[tr("Who's watching?")].waitForExistence(timeout: 10), "Select did not open the picker")
        let cancel = app.buttons[tr("Cancel")]
        focusCancel()
        XCTAssertTrue(cancel.hasFocus, "focus cannot reach Cancel: \(focusedLabel)")
        remote.press(.select)
        XCTAssertTrue(app.buttons[tr("Switch Profile")].waitForExistence(timeout: 20), "Cancel did not return to Settings: \(focusedLabel)")
        XCTAssertFalse(app.staticTexts[tr("Who's watching?")].exists, "the picker is still there, or opened again")
        sleep(3)
        XCTAssertFalse(app.staticTexts[tr("Who's watching?")].exists, "the picker opened again by itself")
        snapshot("top-bar-avatar-cancelled")
    }

    /// The tvOS 17 shell: the profile button belongs to the top bar. A title page pushed on the tab lets the bar scroll
    /// away, so the button goes when the page opens and is back when it closes; it never floats alone over the art.
    func testTopBarProfileButtonLeavesWithAPushedPage() {
        signInAsKid(extraArguments: ["-AntresolTopTabBar", "YES"])
        let profile = app.buttons["shell.profile"]
        XCTAssertTrue(profile.waitForExistence(timeout: 10), "no profile button beside the top bar")
        let details = app.buttons[tr("Details")]
        // Focus starts on the page (the bar is above it): along the hero to Details, and Select opens the title page.
        XCTAssertTrue(moveFocus(.right, to: details, limit: 4), "focus cannot reach Details: \(focusedLabel)")
        remote.press(.select)
        let gone = NSPredicate(format: "exists == false")
        let pageOpened = XCTWaiter().wait(for: [expectation(for: gone, evaluatedWith: details)], timeout: 20)
        XCTAssertEqual(pageOpened, .completed, "no title page: \(focusedLabel)")
        let hidden = XCTWaiter().wait(for: [expectation(for: gone, evaluatedWith: profile)], timeout: 10)
        XCTAssertEqual(hidden, .completed, "the profile button floats over the title page")
        snapshot("top-bar-page-no-profile")
        remote.press(.menu)
        XCTAssertTrue(details.waitForExistence(timeout: 20), "Menu did not return to Home: \(focusedLabel)")
        XCTAssertTrue(profile.waitForExistence(timeout: 10), "the profile button did not come back with the bar")
    }

    /// Settings kept its page, now behind its own entry: the profile's buttons and the settings rows.
    func testSettingsTabStillReachable() {
        signInAsKid()
        XCTAssertTrue(openSidebarEntry(tr("Settings"), showing: app.buttons[tr("Switch Profile")]),
                      "no Settings: \(focusedLabel)")
        XCTAssertFalse(app.staticTexts[tr("Who's watching?")].exists, "the picker opened instead of Settings")
        XCTAssertTrue(setting(tr("Video Quality")).waitForExistence(timeout: 10), "no settings rows: \(focusedLabel)")
    }

    /// A password profile picked from the avatar, the password never entered: Cancel, Cancel, and the same profile is on Home.
    func testPasswordCancelKeepsProfile() {
        signInAsKid()
        XCTAssertTrue(openSidebarEntry("Kiddo", prefix: true, showing: app.staticTexts[tr("Who's watching?")]),
                      "the avatar did not open the picker: \(focusedLabel)")
        // the picker starts on the current profile; the first one has a password
        sleep(2)
        remote.press(.left)
        sleep(1)
        remote.press(.select)
        let password = app.secureTextFields.firstMatch
        XCTAssertTrue(password.waitForExistence(timeout: 10), "no password field: \(focusedLabel)")
        let cancel = app.buttons[tr("Cancel")]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "no Cancel on the password page")
        XCTAssertTrue(moveFocus(.down, to: cancel, limit: 4), "focus cannot reach Cancel: \(focusedLabel)")
        remote.press(.select)
        // back on the picker (nobody signed in), then Cancel there
        XCTAssertTrue(app.staticTexts[tr("Who's watching?")].waitForExistence(timeout: 10), "no picker after Cancel")
        XCTAssertFalse(password.exists, "the password field is still there")
        let back = app.buttons[tr("Cancel")]
        XCTAssertTrue(moveFocus(.down, to: back, limit: 4), "focus cannot reach Cancel: \(focusedLabel)")
        remote.press(.select)
        XCTAssertTrue(app.buttons[tr("Details")].waitForExistence(timeout: 20), "no Home after cancelling: \(focusedLabel)")
        // still the kid: its entry is in the sidebar, and no other profile's
        XCTAssertTrue(openSidebarEntry("Kiddo", prefix: true, showing: app.staticTexts[tr("Who's watching?")]),
                      "the profile changed: \(focusedLabel)")
    }

    /// «Спрашивать профиль при запуске»: switched on in Settings, the next start of the app opens «Who's watching?» over the
    /// restored profile (no password, no sign-in), and Cancel returns to that profile; switched off again, the start goes
    /// straight in. Each start is a real one: the app is terminated and launched again with the saved session.
    func testAskAtLaunchOpensThePickerOnAColdStart() {
        signInAsKid()
        toggleAskAtLaunch(expecting: "On")

        relaunch()
        XCTAssertTrue(app.staticTexts[tr("Who's watching?")].waitForExistence(timeout: 30),
                      "the start did not ask who is watching: \(focusedLabel)")
        let cancel = app.buttons[tr("Cancel")]
        XCTAssertTrue(cancel.waitForExistence(timeout: 10), "no Cancel on the picker that opened at the start")
        snapshot("ask-at-launch-picker")
        focusCancel()
        XCTAssertTrue(cancel.hasFocus, "focus cannot reach Cancel: \(focusedLabel)")
        remote.press(.select)
        XCTAssertTrue(app.buttons[tr("Details")].waitForExistence(timeout: 30), "Cancel did not return to the profile's Home: \(focusedLabel)")
        XCTAssertFalse(app.staticTexts[tr("Who's watching?")].exists, "the picker is still there")
        sleep(3)
        XCTAssertFalse(app.staticTexts[tr("Who's watching?")].exists, "the picker opened again by itself")
        // still the kid (the profile the start restored), signed in, not another one
        XCTAssertTrue(openSidebarEntry("Kiddo", prefix: true, showing: app.staticTexts[tr("Who's watching?")]),
                      "the profile changed: \(focusedLabel)")
        remote.press(.menu)
        XCTAssertTrue(app.buttons[tr("Details")].waitForExistence(timeout: 20), "no Home after Menu on the picker: \(focusedLabel)")

        toggleAskAtLaunch(expecting: "Off")
        relaunch()
        XCTAssertTrue(app.buttons[tr("Details")].waitForExistence(timeout: 30), "the start with the setting off did not go straight in")
        XCTAssertFalse(app.staticTexts[tr("Who's watching?")].exists, "the start asked with the setting off")
    }

    /// A Top Shelf link (`antresol://item/19`) that opens the app with «Спрашивать профиль при запуске» on waits for the pick: the
    /// shell under the picker does not take it (the profile is not yet confirmed), and the profile that is picked (not the one the
    /// start restored) opens it. On the QR port: the third profile is an adult without a password, the second the kid. The linked
    /// page is told from Home by its «Mark as Watched» button (Home has a «Resume» of its own, so that one proves nothing).
    func testTopShelfLinkAtAColdStartWaitsForThePick() {
        let pairing = pairingServer
        app.launchArguments += ["-AntresolResetSession", "YES", "-AntresolServerURL", pairing, "-AntresolNoDiscovery", "YES",
                                "-AppleLanguages", "(\(language))", "-tv.mode", "channels", "-tv.filter", "all"]
        app.launch()
        let phoneSignIn = app.buttons[tr("Sign In with the Remote")]
        XCTAssertTrue(phoneSignIn.waitForExistence(timeout: 30), "no QR sign-in screen")
        for _ in 0..<10 where !phoneSignIn.hasFocus { sleep(1) }
        XCTAssertTrue(phoneSignIn.hasFocus, "focus is not on the remote sign-in: \(focusedLabel)")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts[tr("Who's watching?")].waitForExistence(timeout: 30), "no profiles")
        sleep(2)
        remote.press(.right)
        remote.press(.right)
        remote.press(.select)
        XCTAssertTrue(app.buttons[tr("Details")].waitForExistence(timeout: 30), "no Home")
        sleep(3)
        toggleAskAtLaunch(expecting: "On")

        relaunch(server: pairing, extraArguments: ["-AntresolOpenURL", "antresol://item/19"])
        XCTAssertTrue(app.staticTexts[tr("Who's watching?")].waitForExistence(timeout: 30), "the start did not ask who is watching")
        sleep(3)
        XCTAssertFalse(app.buttons[tr("Mark as Watched")].exists, "the linked page opened under the question")
        // the picker starts on the restored profile (the third tile); the kid is the one to its left
        snapshot("link-picker")
        remote.press(.left)
        sleep(1)
        remote.press(.select)
        XCTAssertTrue(app.buttons[tr("Mark as Watched")].waitForExistence(timeout: 40),
                      "the profile that was picked did not get the linked page: \(focusedLabel)")
        snapshot("link-opened-for-the-pick")
        XCTAssertFalse(app.staticTexts[tr("Who's watching?")].exists, "the picker is still there")

        toggleAskAtLaunch(expecting: "Off")
    }

    // MARK: navigation

    /// Fresh session on the mock's main port, signed in as its second profile (a kid, no password).
    private func signInAsKid(extraArguments: [String] = []) {
        app.launchArguments += ["-AntresolResetSession", "YES", "-AntresolServerURL", server, "-AntresolNoDiscovery", "YES",
                                "-AppleLanguages", "(\(language))", "-tv.mode", "channels", "-tv.filter", "all"] + extraArguments
        app.launch()
        XCTAssertTrue(app.staticTexts[tr("Who's watching?")].waitForExistence(timeout: 30), "no profiles")
        sleep(2)
        remote.press(.right)
        remote.press(.select)
        XCTAssertTrue(app.buttons[tr("Details")].waitForExistence(timeout: 30), "no Home")
        sleep(3)
    }

    /// Left into the sidebar, up or down to the entry titled `title` (beginning with it when `prefix`), Select, and
    /// whether `marker` appears.
    private func openSidebarEntry(_ title: String, prefix: Bool = false, showing marker: XCUIElement) -> Bool {
        let focused = app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
        func inSidebar() -> Bool { focused.exists && focused.frame.minX < 1 && focused.frame.width < 600 && focused.frame.height < 150 }
        for _ in 0..<2 {
            for _ in 0..<6 where !inSidebar() {
                remote.press(.left)
                sleep(1)
            }
            let entries = app.buttons.matching(NSPredicate(format: prefix ? "label BEGINSWITH %@" : "label == %@", title)).allElementsBoundByIndex
            guard inSidebar(), let entry = entries.first(where: { $0.frame.minX < 1 && $0.frame.width < 600 }) else { continue }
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

    /// Settings → «This Apple TV» → the row «Ask Who's Watching at Launch»: Select flips it, and it then reads `expecting`
    /// ("On" or "Off").
    private func toggleAskAtLaunch(expecting: String) {
        XCTAssertTrue(openSidebarEntry(tr("Settings"), showing: app.buttons[tr("Switch Profile")]), "no Settings: \(focusedLabel)")
        sleep(2)
        remote.press(.down)
        sleep(1)
        moveFocus(.right, to: setting(tr("Video Quality")), limit: 3)
        let row = app.buttons["settings.askProfileAtLaunch"]
        XCTAssertTrue(moveFocus(.down, to: row, limit: 14), "focus cannot reach the row: \(focusedLabel)")
        let title = tr("Ask Who's Watching at Launch")
        XCTAssertTrue(row.label.hasPrefix(title) && row.label.hasSuffix(tr(expecting == "On" ? "Off" : "On")), "unexpected row: \(row.label)")
        remote.press(.select)
        sleep(1)
        XCTAssertTrue(row.label.hasPrefix(title) && row.label.hasSuffix(tr(expecting)), "the row did not turn \(expecting): \(row.label)")
        snapshot("ask-at-launch-\(expecting.lowercased())")
    }

    /// A real start of the app with the saved session: terminated, launched again without resetting it.
    private func relaunch(server: String? = nil, extraArguments: [String] = []) {
        app.terminate()
        app.launchArguments = ["-AntresolServerURL", server ?? self.server, "-AntresolNoDiscovery", "YES",
                               "-AppleLanguages", "(\(language))", "-tv.mode", "channels", "-tv.filter", "all"] + extraArguments
        app.launch()
    }

    /// A settings row by its title (its label also carries the value).
    private func setting(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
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

    /// Cancel is the first pill under the profile tiles: down from a tile, then left to it.
    private func focusCancel() {
        let cancel = app.buttons[tr("Cancel")]
        for _ in 0..<3 where !cancel.hasFocus {
            remote.press(.down)
            sleep(1)
        }
        for _ in 0..<3 where !cancel.hasFocus {
            remote.press(.left)
            sleep(1)
        }
    }

    private var focusedFrame: CGRect {
        let focused = app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
        return focused.exists ? focused.frame : .zero
    }

    /// Focus is on something in the top bar's band (its tabs, or the profile button beside them).
    private var focusInTopBar: Bool {
        let frame = focusedFrame
        return frame.height > 0 && frame.midY < 160
    }

    /// Focus is on an entry of the sidebar (a row that starts at the screen's edge).
    private var sidebarHasFocus: Bool {
        let frame = focusedFrame
        return frame.minX < 1 && frame.width < 600 && frame.height < 150 && frame.height > 0
    }

    /// The mock's port with QR sign-in: the one after the main port.
    private var pairingServer: String {
        let parts = server.split(separator: ":")
        guard parts.count == 2, let port = Int(parts[1]) else { return server }
        return "\(parts[0]):\(port + 1)"
    }

    private func attach(_ name: String, _ text: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func snapshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private var focusedLabel: String {
        let focused = app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
        return focused.exists ? "\(focused.identifier) \(focused.label) \(focused.frame)" : "none"
    }

    /// The app's own string for `key` in the language the run is in (the key itself in English).
    private func tr(_ key: String) -> String {
        guard language != "en" else { return key }
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("AntresolTV/Resources/\(language).lproj/Localizable.strings").path
        return (NSDictionary(contentsOfFile: path) as? [String: String])?[key] ?? key
    }
}
