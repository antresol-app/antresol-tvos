import XCTest

/// Confirming a change of profile on the TV (a QR bound to the profile, «Enter Password», a Family member's password) and the
/// server's «Вход на ТВ» («Спрашивать» / «Помнить всех»), against `scripts/mock-server.py` started with `MOCK_TV_REMEMBER=0`
/// at the address in `TEST_RUNNER_ANTRESOL_MOCK_TV_SIGNIN` (its second port: the profiles Daria, Kiddo, Семья, Павел and
/// Konstantin Konstantinopolsky, the hooks `/mock/tv-signin/<mode>`, `/mock/revoke/<token>`, `/mock/pair-ttl/<s>`,
/// `/mock/pair-refuse`). They skip themselves otherwise. `TEST_RUNNER_SHOTS_DIR` also gets the pictures as PNG.
/// A test never presses Select on a control it did not see focused.
final class ProfileConfirmUITests: XCTestCase {
    private let mockAddress = ProcessInfo.processInfo.environment["ANTRESOL_MOCK_TV_SIGNIN"] ?? ""
    private let language = ProcessInfo.processInfo.environment["ANTRESOL_TEST_LANGUAGE"] ?? "en"
    private let shotsDir = ProcessInfo.processInfo.environment["SHOTS_DIR"] ?? ""
    private let remote = XCUIRemote.shared
    private let app = XCUIApplication()

    private static let konstantin = "Konstantin Konstantinopolsky"

    override func setUpWithError() throws {
        try XCTSkipIf(mockAddress.isEmpty, "needs scripts/mock-server.py with MOCK_TV_REMEMBER=0 and ANTRESOL_MOCK_TV_SIGNIN")
        // A press after a failed step would land on whatever has focus: stop at the first failure.
        continueAfterFailure = false
        XCTAssertNotNil(mock("POST", "/mock/reset"), "no answer from the mock's second port")
    }

    // MARK: «Спрашивать»

    /// A profile with a password opens its QR first; «Enter Password» is the other way, «Back» on the password returns to the
    /// QR, and Menu on the QR to «Who's watching?». The code is bound to Daria.
    func testPasswordProfileOpensQRFirst() {
        startOnPicker()
        pick("Daria")
        XCTAssertTrue(confirmTitle("Daria").waitForExistence(timeout: 20), "no QR for Daria: \(focusedLabel)")
        XCTAssertTrue(app.staticTexts[tr("or code %@ in the app").replacingOccurrences(of: "%@", with: "ABC 234")].waitForExistence(timeout: 10),
                      "no code line under the QR")
        let enter = app.buttons[tr("Enter Password")]
        XCTAssertTrue(waitForFocus(enter), "«Enter Password» is not focused: \(focusedLabel)")
        XCTAssertTrue(app.buttons[tr("Back")].exists, "no «Back»")
        sleep(2)
        snapshot("password-qr")
        XCTAssertTrue(waitForEvent(10) { $0["path"] as? String == "/api/auth/pair/start" && self.body($0)["userId"] as? Int == 1 },
                      "the code is not bound to Daria")

        remote.press(.select)
        let field = app.secureTextFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no password field: \(focusedLabel)")
        let back = app.buttons[tr("Back")]
        XCTAssertTrue(moveFocus(.down, to: back, limit: 4), "focus cannot reach «Back»: \(focusedLabel)")
        remote.press(.select)
        XCTAssertTrue(confirmTitle("Daria").waitForExistence(timeout: 10), "«Back» did not return to the QR: \(focusedLabel)")

        remote.press(.menu)
        XCTAssertTrue(app.staticTexts[tr("Who's watching?")].waitForExistence(timeout: 10), "Menu did not return to the picker")
        XCTAssertFalse(confirmTitle("Daria").exists, "the QR is still there")
    }

    /// Review Focus 3: a Family's «Enter Password» asks who enters it: its own password, Daria and Павел; Konstantin (no password)
    /// is there but cannot be picked, and says why; the kid is not offered. Daria's password signs the Family in (`memberId`).
    func testFamilyMemberPassword() {
        startOnPicker()
        pick("Семья")
        XCTAssertTrue(app.staticTexts[tr("Confirm on any member's phone")].waitForExistence(timeout: 20), "no QR for the Family: \(focusedLabel)")
        let enter = app.buttons[tr("Enter Password")]
        XCTAssertTrue(waitForFocus(enter), "«Enter Password» is not focused: \(focusedLabel)")
        sleep(2)
        snapshot("family-qr")
        remote.press(.select)

        XCTAssertTrue(app.staticTexts[tr("Who is entering the password?")].waitForExistence(timeout: 10), "no member picker: \(focusedLabel)")
        let own = app.buttons[tr("%@'s password").replacingOccurrences(of: "%@", with: "Семья")]
        let daria = app.buttons["Daria"]
        let pavel = app.buttons["Павел"]
        let konstantin = app.buttons[Self.konstantin]
        XCTAssertTrue(own.exists, "no choice of the Family's own password")
        XCTAssertTrue(daria.exists && daria.isEnabled, "Daria cannot be picked")
        XCTAssertTrue(pavel.exists && pavel.isEnabled, "Павел cannot be picked")
        XCTAssertTrue(konstantin.exists, "the member without a password is not shown")
        XCTAssertFalse(konstantin.isEnabled, "the member without a password can be picked")
        let caption = tr("%@ has no password — confirm on the phone").replacingOccurrences(of: "%@", with: Self.konstantin)
        XCTAssertTrue(app.staticTexts[caption].exists, "no word on why Konstantin cannot be picked")
        XCTAssertFalse(app.buttons["Kiddo"].exists, "the kid is offered")
        XCTAssertTrue(waitForFocus(own), "the Family's own password is not focused first: \(focusedLabel)")
        sleep(2)
        snapshot("family-members")

        // Down from a tile, the first or one further along, reaches «Back»
        let back = app.buttons[tr("Back")]
        remote.press(.down)
        XCTAssertTrue(waitForFocus(back), "Down from the first tile does not reach «Back»: \(focusedLabel)")
        remote.press(.up)
        sleep(1)
        XCTAssertTrue(moveFocus(.right, to: daria, limit: 3) || moveFocus(.left, to: daria, limit: 3), "focus cannot reach Daria: \(focusedLabel)")
        remote.press(.down)
        XCTAssertTrue(waitForFocus(back), "Down from Daria does not reach «Back»: \(focusedLabel)")
        remote.press(.up)
        sleep(1)
        XCTAssertTrue(moveFocus(.right, to: daria, limit: 3) || moveFocus(.left, to: daria, limit: 3), "focus cannot reach Daria: \(focusedLabel)")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Daria"].waitForExistence(timeout: 10), "the password page is not Daria's")
        enterPassword()
        XCTAssertTrue(app.buttons[tr("Details")].waitForExistence(timeout: 30), "no Home after the member's password: \(focusedLabel)")
        XCTAssertTrue(waitForEvent(5) {
            $0["path"] as? String == "/api/auth/token" && self.body($0)["userId"] as? Int == 3 && self.body($0)["memberId"] as? Int == 1
        }, "the Family was not signed in with Daria's password")
    }

    /// An older core (`GET /api/auth/tv-signin` is a 404): the password at once, as before, and no QR.
    func testLegacyServerAsksPasswordAtOnce() {
        XCTAssertNotNil(mock("POST", "/mock/tv-signin/legacy"))
        startOnPicker()
        pick("Daria")
        XCTAssertTrue(app.secureTextFields.firstMatch.waitForExistence(timeout: 20), "no password field: \(focusedLabel)")
        XCTAssertFalse(confirmTitle("Daria").exists, "a QR on an older core")
        XCTAssertTrue(app.buttons[tr("Cancel")].exists, "the password page from the picker has no «Cancel»")
    }

    /// Review Focus 5: an expired code is renewed and stays bound to the profile; when the profile is gone (a 400 on the bound
    /// start) the TV returns to «Who's watching?» and loads the profiles again, without starting codes every few seconds.
    func testCodeRenewKeepsTarget() {
        XCTAssertNotNil(mock("POST", "/mock/pair-ttl/5"))
        startOnPicker()
        pick("Daria")
        XCTAssertTrue(confirmTitle("Daria").waitForExistence(timeout: 20), "no QR for Daria: \(focusedLabel)")
        let bound: ([String: Any]) -> Bool = { $0["path"] as? String == "/api/auth/pair/start" && self.body($0)["userId"] as? Int == 1 }
        XCTAssertTrue(wait(40) { self.mockEvents().filter(bound).count >= 2 }, "no second bound start: \(mockEvents().filter(bound).count)")

        XCTAssertNotNil(mock("POST", "/mock/pair-refuse"))
        let refusedAt = Date().timeIntervalSince1970
        XCTAssertTrue(app.staticTexts[tr("Who's watching?")].waitForExistence(timeout: 30), "the TV stayed on the QR of a deleted profile")
        XCTAssertTrue(waitForEvent(10) { $0["path"] as? String == "/api/profiles" && ($0["t"] as? Double ?? 0) > refusedAt },
                      "the profiles were not loaded again")
        let starts = mockEvents().filter(bound).count
        sleep(12)
        XCTAssertEqual(mockEvents().filter(bound).count, starts, "codes are still started for the deleted profile")
    }

    // MARK: «Помнить всех»

    /// Review Focus 1: a kid watched, then «Sign Out», then a restart. Daria's token is stored, yet she asks (the QR); a
    /// passwordless adult asks too, by QR only.
    func testRememberKidToAdultAsksEvenWithToken() {
        XCTAssertNotNil(mock("POST", "/mock/tv-signin/remember"))
        startOnPicker()
        signInWithPassword("Daria")
        switchProfile(from: "Daria", to: "Kiddo")
        XCTAssertTrue(app.buttons[tr("Details")].waitForExistence(timeout: 30), "the kid did not go straight in: \(focusedLabel)")
        signOut()
        relaunch()
        reachPicker()
        pick("Daria")
        XCTAssertTrue(confirmTitle("Daria").waitForExistence(timeout: 20), "Daria went in after the kid without a confirmation: \(focusedLabel)")
        XCTAssertTrue(app.buttons[tr("Enter Password")].exists, "no «Enter Password» for a profile with a password")

        remote.press(.menu)
        XCTAssertTrue(app.staticTexts[tr("Who's watching?")].waitForExistence(timeout: 10), "Menu did not return to the picker")
        pick(Self.konstantin)
        XCTAssertTrue(confirmTitle(Self.konstantin).waitForExistence(timeout: 20), "the passwordless adult went in after the kid: \(focusedLabel)")
        XCTAssertFalse(app.buttons[tr("Enter Password")].exists, "«Enter Password» for a profile without one")
        XCTAssertTrue(waitForFocus(app.buttons[tr("Back")]), "«Back» is not focused: \(focusedLabel)")
        sleep(2)
        snapshot("kid-to-adult-qr-only")
    }

    /// From the Family to Daria, whose token is stored: straight in, no QR.
    func testRememberAdultSwitchNoConfirm() {
        XCTAssertNotNil(mock("POST", "/mock/tv-signin/remember"))
        startOnPicker()
        signInWithPassword("Daria")
        openPicker(over: "Daria")
        pick("Семья")
        XCTAssertTrue(app.staticTexts[tr("Confirm on any member's phone")].waitForExistence(timeout: 20), "no QR for the Family: \(focusedLabel)")
        XCTAssertTrue(waitForFocus(app.buttons[tr("Enter Password")]), "«Enter Password» is not focused: \(focusedLabel)")
        remote.press(.select)
        let own = app.buttons[tr("%@'s password").replacingOccurrences(of: "%@", with: "Семья")]
        XCTAssertTrue(own.waitForExistence(timeout: 10) && waitForFocus(own), "the Family's own password is not focused: \(focusedLabel)")
        remote.press(.select)
        enterPassword()
        XCTAssertTrue(app.buttons[tr("Details")].waitForExistence(timeout: 30), "no Home in the Family: \(focusedLabel)")
        sleep(3)

        let before = Date().timeIntervalSince1970
        switchProfile(from: "Семья", to: "Daria")
        XCTAssertTrue(app.buttons[tr("Details")].waitForExistence(timeout: 30), "Daria did not go straight in: \(focusedLabel)")
        XCTAssertFalse(confirmTitle("Daria").exists, "a QR for Daria")
        let events = mockEvents().filter { ($0["t"] as? Double ?? 0) > before }
        XCTAssertTrue(events.contains { $0["path"] as? String == "/api/me" && $0["token"] as? String == "tok-daria" }, "Daria's stored token was not used")
        XCTAssertFalse(events.contains { $0["path"] as? String == "/api/auth/pair/start" }, "a code was started")
        XCTAssertFalse(events.contains { $0["path"] as? String == "/api/auth/token" }, "Daria signed in again")
    }

    /// Review Focus 2: in «Помнить всех» Daria's and Павел's tokens are stored; the admin turns it back to «Спрашивать»; the
    /// next change of profile asks Daria (the QR), revokes Павел's token with its own Bearer, and keeps the passwordless one's.
    func testAskSweepsRememberedTokens() {
        XCTAssertNotNil(mock("POST", "/mock/tv-signin/remember"))
        startOnPicker()
        signInWithPassword("Daria")
        openPicker(over: "Daria")
        pick("Павел")
        XCTAssertTrue(confirmTitle("Павел").waitForExistence(timeout: 20), "no QR for Павел: \(focusedLabel)")
        XCTAssertTrue(waitForFocus(app.buttons[tr("Enter Password")]), "«Enter Password» is not focused: \(focusedLabel)")
        remote.press(.select)
        enterPassword()
        XCTAssertTrue(app.buttons[tr("Details")].waitForExistence(timeout: 30), "no Home for Павел: \(focusedLabel)")
        sleep(3)
        switchProfile(from: "Павел", to: Self.konstantin)
        XCTAssertTrue(app.buttons[tr("Details")].waitForExistence(timeout: 30), "no Home for Konstantin: \(focusedLabel)")
        sleep(3)
        XCTAssertFalse(mockEvents().contains { $0["path"] as? String == "/api/logout" }, "«Помнить всех» revoked a token")

        XCTAssertNotNil(mock("POST", "/mock/tv-signin/ask"))
        openPicker(over: "Konstantin")
        pick("Daria")
        XCTAssertTrue(confirmTitle("Daria").waitForExistence(timeout: 20), "Daria went in without a confirmation in «Спрашивать»: \(focusedLabel)")
        XCTAssertTrue(waitForFocus(app.buttons[tr("Enter Password")]), "«Enter Password» is not focused: \(focusedLabel)")
        remote.press(.select)
        enterPassword()
        XCTAssertTrue(app.buttons[tr("Details")].waitForExistence(timeout: 30), "no Home for Daria: \(focusedLabel)")
        XCTAssertTrue(waitForEvent(10) { $0["path"] as? String == "/api/logout" && $0["token"] as? String == "tok-pavel" },
                      "Павел's token was not revoked")
        let logouts = mockEvents().filter { $0["path"] as? String == "/api/logout" }.compactMap { $0["token"] as? String }
        XCTAssertFalse(logouts.contains("tok-konstantin"), "the passwordless profile's token was revoked")
        XCTAssertFalse(logouts.contains("tok-daria"), "the incoming profile's token was revoked")
    }

    /// Review Focus 4: Daria's stored token was revoked on the server; `/api/me` answers 401, the token is forgotten and her QR
    /// shows, not an error.
    func testRevokedRememberedTokenShowsConfirm() {
        XCTAssertNotNil(mock("POST", "/mock/tv-signin/remember"))
        startOnPicker()
        signInWithPassword("Daria")
        switchProfile(from: "Daria", to: Self.konstantin)
        XCTAssertTrue(app.buttons[tr("Details")].waitForExistence(timeout: 30), "no Home for Konstantin: \(focusedLabel)")
        sleep(3)
        XCTAssertNotNil(mock("POST", "/mock/revoke/tok-daria"))
        openPicker(over: "Konstantin")
        pick("Daria")
        XCTAssertTrue(confirmTitle("Daria").waitForExistence(timeout: 20), "no QR after the revoked token: \(focusedLabel)")
        XCTAssertTrue(app.buttons[tr("Enter Password")].exists)
        XCTAssertTrue(waitForEvent(5) { $0["path"] as? String == "/api/me" && $0["token"] as? String == "tok-daria" }, "the stored token was not tried")
        XCTAssertEqual(app.images.matching(identifier: "exclamationmark.circle.fill").count, 0, "an error is shown")
    }

    /// Review Focus 6: a kid's session restored at a start (signed in before the TV recorded anything), then «Sign Out»: the next
    /// adult asks, even a passwordless one with nothing else stored on this TV.
    func testRestoredKidSessionGuards() {
        XCTAssertNotNil(mock("POST", "/mock/tv-signin/remember"))
        startOnPicker()
        pick("Kiddo")
        XCTAssertTrue(app.buttons[tr("Details")].waitForExistence(timeout: 30), "the kid did not go straight in: \(focusedLabel)")
        relaunch(extraArguments: ["-AntresolForgetTVMemory", "YES"])
        XCTAssertTrue(app.buttons[tr("Details")].waitForExistence(timeout: 30), "the kid's session was not restored: \(focusedLabel)")
        sleep(3)
        signOut()
        reachPicker()
        pick(Self.konstantin)
        XCTAssertTrue(confirmTitle(Self.konstantin).waitForExistence(timeout: 20), "an adult went in after the restored kid: \(focusedLabel)")
        XCTAssertFalse(app.buttons[tr("Enter Password")].exists, "«Enter Password» for a profile without one")
    }

    // MARK: steps

    /// A clean start on the mock's second port (no tokens, nothing remembered), past the QR sign-in to «Who's watching?».
    private func startOnPicker() {
        app.launchArguments += ["-AntresolResetSession", "YES", "-AntresolForgetProfiles", "YES", "-AntresolServerURL", pairingServer,
                                "-AntresolNoDiscovery", "YES", "-AppleLanguages", "(\(language))", "-tv.mode", "channels", "-tv.filter", "all"]
        app.launch()
        reachPicker()
    }

    /// From the QR sign-in screen (or the picker) to «Who's watching?».
    private func reachPicker() {
        let picker = app.staticTexts[tr("Who's watching?")]
        let phoneSignIn = app.buttons[tr("Sign In with the Remote")]
        for _ in 0..<30 where !picker.exists && !phoneSignIn.exists { sleep(1) }
        if !picker.exists {
            XCTAssertTrue(waitForFocus(phoneSignIn, seconds: 10), "focus is not on the remote sign-in: \(focusedLabel)")
            remote.press(.select)
        }
        XCTAssertTrue(picker.waitForExistence(timeout: 30), "no profiles")
        sleep(2)
    }

    /// The app terminated and launched again with its saved session.
    private func relaunch(extraArguments: [String] = []) {
        app.terminate()
        app.launchArguments = ["-AntresolServerURL", pairingServer, "-AntresolNoDiscovery", "YES", "-AppleLanguages", "(\(language))",
                               "-tv.mode", "channels", "-tv.filter", "all"] + extraArguments
        app.launch()
    }

    /// Moves along the picker's tiles to the profile named `name` and selects it.
    private func pick(_ name: String) {
        let names = ["Daria", "Kiddo", "Семья", "Павел", Self.konstantin]
        for _ in 0..<12 {
            let label = focusedElementLabel
            if label.hasPrefix(name) { break }
            guard let here = names.firstIndex(where: { label.hasPrefix($0) }), let there = names.firstIndex(of: name) else {
                sleep(1)
                continue
            }
            remote.press(there > here ? .right : .left)
            sleep(1)
        }
        XCTAssertTrue(focusedElementLabel.hasPrefix(name), "focus cannot reach \(name): \(focusedLabel)")
        remote.press(.select)
    }

    /// Picks `name`, its QR, «Enter Password», the password: Home.
    private func signInWithPassword(_ name: String) {
        pick(name)
        XCTAssertTrue(confirmTitle(name).waitForExistence(timeout: 20), "no QR for \(name): \(focusedLabel)")
        XCTAssertTrue(waitForFocus(app.buttons[tr("Enter Password")]), "«Enter Password» is not focused: \(focusedLabel)")
        remote.press(.select)
        enterPassword()
        XCTAssertTrue(app.buttons[tr("Details")].waitForExistence(timeout: 30), "no Home for \(name): \(focusedLabel)")
        sleep(3)
    }

    /// Types a password into the focused field and signs in.
    private func enterPassword() {
        let field = app.secureTextFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no password field: \(focusedLabel)")
        sleep(1)
        remote.press(.select) // opens the keyboard
        sleep(2)
        // digits: the Russian keyboard of the simulator has no Latin letters to type
        field.typeText("2580")
        sleep(1)
        XCTAssertFalse((field.value as? String ?? "").isEmpty, "the password was not typed: \(field.value ?? "nil")")
        remote.press(.menu) // closes the keyboard, the text stays
        sleep(2)
        let signIn = app.buttons[tr("Sign In")]
        XCTAssertTrue(moveFocus(.down, to: signIn, limit: 4), "focus cannot reach «Sign In»: \(focusedLabel)")
        remote.press(.select)
    }

    /// The sidebar's profile entry (`current`) opens the picker over the session.
    private func openPicker(over current: String) {
        XCTAssertTrue(openSidebarEntry(current, prefix: true, showing: app.staticTexts[tr("Who's watching?")]),
                      "the avatar did not open the picker: \(focusedLabel)")
        sleep(2)
    }

    private func switchProfile(from current: String, to name: String) {
        openPicker(over: current)
        pick(name)
    }

    /// Settings → «Sign Out», confirmed.
    private func signOut() {
        XCTAssertTrue(openSidebarEntry(tr("Settings"), showing: app.buttons[tr("Switch Profile")]), "no Settings: \(focusedLabel)")
        sleep(2)
        let signOut = app.buttons[tr("Sign Out")]
        XCTAssertTrue(moveFocus(.right, to: app.buttons[tr("Switch Profile")], limit: 3) || signOut.hasFocus, "focus cannot reach the profile column: \(focusedLabel)")
        XCTAssertTrue(moveFocus(.down, to: signOut, limit: 3), "focus cannot reach «Sign Out»: \(focusedLabel)")
        remote.press(.select)
        sleep(2)
        // the confirmation starts on Cancel; its «Sign Out» is next to it
        XCTAssertTrue(wait(5) { self.focusedElementLabel == self.tr("Cancel") }, "no confirmation: \(focusedLabel)")
        var trace = ""
        for direction in [XCUIRemote.Button.up, .up, .down, .down, .down, .left, .right] where focusedElementLabel != tr("Sign Out") {
            remote.press(direction)
            sleep(1)
            trace += "\(focusedLabel)\n"
        }
        if focusedElementLabel != tr("Sign Out") {
            let attachment = XCTAttachment(string: trace + app.debugDescription)
            attachment.name = "sign-out-dialog"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        XCTAssertEqual(focusedElementLabel, tr("Sign Out"), "the confirmation's «Sign Out» is not focused: \(focusedLabel)")
        remote.press(.select)
        let picker = app.staticTexts[tr("Who's watching?")]
        let phoneSignIn = app.buttons[tr("Sign In with the Remote")]
        XCTAssertTrue(wait(30) { picker.exists || phoneSignIn.exists }, "no sign-in screen after «Sign Out»: \(focusedLabel)")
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

    // MARK: helpers

    private func confirmTitle(_ name: String) -> XCUIElement {
        app.staticTexts[tr("Confirm on %@'s phone").replacingOccurrences(of: "%@", with: name)]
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

    private func waitForFocus(_ element: XCUIElement, seconds: Int = 5) -> Bool {
        wait(TimeInterval(seconds)) { element.exists && element.hasFocus }
    }

    private func wait(_ limit: TimeInterval, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(limit)
        while Date() < end {
            if condition() { return true }
            usleep(500_000)
        }
        return condition()
    }

    private func waitForEvent(_ limit: TimeInterval, _ match: @escaping ([String: Any]) -> Bool) -> Bool {
        wait(limit) { self.mockEvents().contains(where: match) }
    }

    /// The JSON body an event carries (`pair/start`, `auth/token`).
    private func body(_ event: [String: Any]) -> [String: Any] {
        guard let text = event["body"] as? String,
              let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        else { return [:] }
        return object
    }

    private func mockEvents() -> [[String: Any]] {
        guard let data = mock("GET", "/mock/events"),
              let events = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return [] }
        return events
    }

    /// A request to the mock's second port; the answer's body, nil when it was not a 200. A plain socket:
    /// the runner has no exception for clear-text HTTP of its own.
    @discardableResult
    private func mock(_ method: String, _ path: String) -> Data? {
        let parts = pairingServer.split(separator: ":")
        guard parts.count == 2, let port = Int(parts[1]) else { return nil }
        var input: InputStream?
        var output: OutputStream?
        Stream.getStreamsToHost(withName: String(parts[0]), port: port, inputStream: &input, outputStream: &output)
        guard let input, let output else { return nil }
        input.open()
        output.open()
        defer {
            input.close()
            output.close()
        }
        let request = Array("\(method) \(path) HTTP/1.1\r\nHost: \(pairingServer)\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8)
        guard output.write(request, maxLength: request.count) == request.count else { return nil }
        var answer = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = input.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            answer.append(buffer, count: count)
        }
        guard let headerEnd = answer.range(of: Data("\r\n\r\n".utf8)),
              String(decoding: answer.prefix(12), as: UTF8.self).hasSuffix("200")
        else { return nil }
        return answer.subdata(in: headerEnd.upperBound..<answer.count)
    }

    /// The mock's port with «Вход на ТВ»: the one after the address given.
    private var pairingServer: String {
        let parts = mockAddress.split(separator: ":")
        guard parts.count == 2, let port = Int(parts[1]) else { return mockAddress }
        return "\(parts[0]):\(port + 1)"
    }

    private var focusedElementLabel: String {
        let focused = app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
        return focused.exists ? focused.label : ""
    }

    private var focusedLabel: String {
        let focused = app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
        return focused.exists ? "\(focused.identifier) \(focused.label) \(focused.frame)" : "none"
    }

    /// The screen as an attachment, and as `tv-<language>-confirm-<name>.png` in `SHOTS_DIR`.
    private func snapshot(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard !shotsDir.isEmpty else { return }
        try? FileManager.default.createDirectory(atPath: shotsDir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: URL(fileURLWithPath: shotsDir).appendingPathComponent("tv-\(language)-confirm-\(name).png"))
    }

    /// The app's own string for `key` in the language the run is in (the key itself in English).
    private func tr(_ key: String) -> String {
        guard language != "en" else { return key }
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("AntresolTV/Resources/\(language).lproj/Localizable.strings").path
        return (NSDictionary(contentsOfFile: path) as? [String: String])?[key] ?? key
    }
}
