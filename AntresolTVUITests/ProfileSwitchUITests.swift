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

    /// The avatar is not a page: it opens the picker, with the session still alive under it, and Cancel is back on Home.
    func testAvatarOpensProfilePicker() {
        signInAsKid()
        XCTAssertTrue(openSidebarEntry("Kiddo", prefix: true, showing: app.staticTexts[tr("Who's watching?")]),
                      "the avatar did not open the picker: \(focusedLabel)")
        let cancel = app.buttons[tr("Cancel")]
        XCTAssertTrue(cancel.waitForExistence(timeout: 10), "no Cancel on the picker opened from the avatar")
        XCTAssertFalse(app.buttons[tr("Switch Profile")].exists, "the profile page opened instead of the picker")
        XCTAssertTrue(moveFocus(.down, to: cancel, limit: 4), "focus cannot reach Cancel: \(focusedLabel)")
        remote.press(.select)
        XCTAssertTrue(app.buttons[tr("Details")].waitForExistence(timeout: 20), "Cancel did not return to Home: \(focusedLabel)")
        XCTAssertFalse(app.staticTexts[tr("Who's watching?")].exists, "the picker is still there")
    }

    /// Settings kept its page, now behind its own entry: the profile's buttons and the settings rows.
    func testSettingsTabStillReachable() {
        signInAsKid()
        XCTAssertTrue(openSidebarEntry(tr("Settings"), showing: app.buttons[tr("Switch Profile")]),
                      "no Settings: \(focusedLabel)")
        XCTAssertFalse(app.staticTexts[tr("Who's watching?")].exists, "the picker opened instead of Settings")
        remote.press(.down)
        sleep(1)
        XCTAssertTrue(moveFocus(.right, to: setting(tr("Video Quality")), limit: 3), "no settings rows: \(focusedLabel)")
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

    // MARK: navigation

    /// Fresh session on the mock's main port, signed in as its second profile (a kid, no password).
    private func signInAsKid() {
        app.launchArguments += ["-AntresolResetSession", "YES", "-AntresolServerURL", server, "-AntresolNoDiscovery", "YES",
                                "-AppleLanguages", "(\(language))", "-tv.mode", "channels", "-tv.filter", "all"]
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
