import XCTest

/// «Продолжить на TV» over a playing film, against `scripts/mock-server.py`'s second port (its one offer:
/// `POST /mock/sendto/offer/<id>/<itemId>/<positionMs>` writes `sendto.offered` to the app's event stream).
final class OfferBannerUITests: XCTestCase {
    private let server = ProcessInfo.processInfo.environment["ANTRESOL_MOCK_SERVER"] ?? "127.0.0.1:8421"
    private let language = ProcessInfo.processInfo.environment["ANTRESOL_TEST_LANGUAGE"] ?? "en"
    private let remote = XCUIRemote.shared
    private let app = XCUIApplication()

    private var clock: XCUIElement { app.descendants(matching: .any).matching(identifier: "player.position").firstMatch }
    private var banner: XCUIElement { app.descendants(matching: .any).matching(identifier: "offer.banner").firstMatch }
    private var hint: XCUIElement { app.descendants(matching: .any).matching(identifier: "offer.hint").firstMatch }
    private var watch: XCUIElement { app.buttons["offer.watch"] }
    private var notNow: XCUIElement { app.buttons["offer.notNow"] }

    override func setUp() {
        continueAfterFailure = false
        mock("POST", "/mock/reset")
    }

    /// Review Focus 1: the offer comes while the film plays. The film plays on under the banner, the banner
    /// takes no focus (it says «▲ Watch»), Up brings «Watch» with the focus, and one Select plays the sent
    /// place (0:43) of the sent title.
    func testBannerDuringPlaybackKeepsPlaying() {
        playFilmWithAnOffer()
        XCTAssertFalse(watch.exists, "the banner's buttons are up before Up: it took the remote")
        let before = seconds() ?? 0
        sleep(4)
        let after = seconds() ?? 0
        XCTAssertGreaterThanOrEqual(after - before, 3, "the film stopped under the banner: \(before) → \(after)")
        XCTAssertFalse(focusedLabel.contains("offer"), "the banner has the focus: \(focusedLabel)")
        snapshot("offer-1-hint-over-the-film")

        remote.press(.up)
        XCTAssertTrue(waitForFocus(watch), "Up did not bring «Watch» with the focus: \(focusedLabel)")
        let armed = seconds() ?? 0
        sleep(2)
        XCTAssertGreaterThan(seconds() ?? 0, armed, "the film stopped when the buttons came up")
        snapshot("offer-2-watch-focused")

        remote.press(.select)
        XCTAssertTrue(waitForEvent(10) { $0["method"] as? String == "POST" && $0["path"] as? String == "/api/sendto/5/accept" },
                      "«Watch» did not accept the offer")
        XCTAssertTrue(banner.waitForNonExistence(timeout: 10), "the banner stayed after «Watch»")
        // The film again, from the sent place: no resume prompt, a new play from 0:43.
        XCTAssertTrue(wait(30) { (42...52).contains(self.seconds() ?? -1) }, "not playing from 0:43: \(seconds() ?? -1)")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", tr("Resume from %@").replacingOccurrences(of: " %@", with: ""))).firstMatch.exists)
        snapshot("offer-3-playing-the-sent-place")
    }

    /// «Not now»: the banner goes, the server is told, and the remote is the film's again (Up does nothing
    /// more, the film plays on).
    func testNotNowReturnsFocus() {
        playFilmWithAnOffer()
        remote.press(.up)
        XCTAssertTrue(waitForFocus(watch), "Up did not bring the buttons: \(focusedLabel)")
        remote.press(.right)
        XCTAssertTrue(waitForFocus(notNow), "no «Not now» to the right: \(focusedLabel)")
        remote.press(.select)
        XCTAssertTrue(banner.waitForNonExistence(timeout: 10), "the banner stayed after «Not now»")
        XCTAssertTrue(waitForEvent(10) { $0["method"] as? String == "POST" && $0["path"] as? String == "/api/sendto/5/decline" },
                      "«Not now» did not decline the offer")
        sleep(1)
        XCTAssertFalse(focusedLabel.contains("offer"), "the focus stayed on the banner: \(focusedLabel)")
        let before = seconds() ?? 0
        remote.press(.up)
        sleep(3)
        XCTAssertFalse(banner.exists, "the declined offer came back")
        XCTAssertGreaterThan(seconds() ?? 0, before, "the film does not play on after «Not now»")
        snapshot("offer-4-after-not-now")
    }

    /// Review ruling 1: in the shell the card comes without the focus. A Select pressed as it arrives is
    /// the page's (no accept); Up from the top of the page opens it with «Watch» focused, Down closes it and
    /// gives the focus back to the page; Right then Select is «Not now», and so is Menu on «Watch».
    func testShellBannerNeverTakesTheFocus() {
        signInOnSecondPort()
        XCTAssertNotNil(mock("POST", "/mock/reset"), "no answer from the mock's second port")
        XCTAssertTrue(wait(20) { self.openStreams() >= 1 }, "the app has no event stream open")
        let before = focusedLabel
        XCTAssertNotNil(mock("POST", "/mock/sendto/offer/5/19/43000"))
        XCTAssertTrue(banner.waitForExistence(timeout: 15), "no banner in the shell")
        sleep(1)
        XCTAssertFalse(focusedLabel.contains("offer"), "the banner took the focus: \(focusedLabel) (was \(before))")
        snapshot("offer-5-shell-banner-unfocused")
        remote.press(.select)
        sleep(3)
        XCTAssertFalse(mockEvents().contains { $0["path"] as? String == "/api/sendto/5/accept" }, "a Select meant for the page accepted the offer")
        XCTAssertTrue(banner.exists, "the banner went with a Select meant for the page")
        XCTAssertFalse(watch.exists, "the card shows its buttons before it is reached")
        // The nav is a sidebar here: step into the page, then Up from its top row reaches the card.
        remote.press(.right)
        sleep(1)
        XCTAssertTrue(moveFocus(.up, to: watch, limit: 8), "Up from the top did not reach «Watch»: \(focusedLabel)")
        XCTAssertTrue(notNow.exists, "the card opened without «Not now»")
        snapshot("offer-6-shell-watch-reached")
        // Down leaves it: the card closes and the page has the focus.
        remote.press(.down)
        XCTAssertTrue(watch.waitForNonExistence(timeout: 5), "the card stayed open after Down")
        XCTAssertFalse(focusedLabel.contains("offer"), "the focus stayed on the card: \(focusedLabel)")
        XCTAssertTrue(banner.exists, "Down declined the offer")
        XCTAssertTrue(moveFocus(.up, to: watch, limit: 3), "Up again did not reach «Watch»: \(focusedLabel)")
        // Right moves to «Not now» (the card's move handler makes the sideways moves itself; the focus there is not
        // reported as `hasFocus`, so a Select shows it): it declines.
        remote.press(.right)
        sleep(1)
        remote.press(.select)
        XCTAssertTrue(banner.waitForNonExistence(timeout: 10), "Select on «Not now» did not close the card")
        XCTAssertTrue(waitForEvent(10) { $0["method"] as? String == "POST" && $0["path"] as? String == "/api/sendto/5/decline" },
                      "Right then Select did not decline the offer")
        XCTAssertFalse(mockEvents().contains { $0["path"] as? String == "/api/sendto/5/accept" })
        // Menu on «Watch» is «Not now» too.
        XCTAssertNotNil(mock("POST", "/mock/sendto/offer/6/19/43000"))
        XCTAssertTrue(banner.waitForExistence(timeout: 15), "no second offer in the shell")
        XCTAssertTrue(moveFocus(.up, to: watch, limit: 8), "Up from the page did not reach «Watch»: \(focusedLabel)")
        remote.press(.menu)
        XCTAssertTrue(banner.waitForNonExistence(timeout: 10), "Menu on the card did not close it")
        XCTAssertTrue(waitForEvent(10) { $0["method"] as? String == "POST" && $0["path"] as? String == "/api/sendto/6/decline" },
                      "Menu on the card did not decline the offer")
        XCTAssertFalse(mockEvents().contains { $0["path"] as? String == "/api/sendto/6/accept" })
    }

    /// Review Minor 3: while «Watch» waits for a slow answer it keeps the focus, and a second Select never
    /// declines; the film then plays from the sent place.
    func testDoubleSelectWhileAcceptingNeverDeclines() {
        playFilmWithAnOffer()
        XCTAssertNotNil(mock("POST", "/mock/sendto/slow/4"))
        remote.press(.up)
        XCTAssertTrue(waitForFocus(watch), "Up did not bring «Watch» with the focus: \(focusedLabel)")
        remote.press(.select)
        sleep(1)
        XCTAssertTrue(watch.exists && watch.hasFocus, "«Watch» lost the focus while busy: \(focusedLabel)")
        snapshot("offer-7-watch-busy")
        remote.press(.select)
        XCTAssertTrue(banner.waitForNonExistence(timeout: 15), "the banner stayed after the answer")
        XCTAssertFalse(mockEvents().contains { $0["path"] as? String == "/api/sendto/5/decline" }, "a second Select declined the offer")
        XCTAssertTrue(wait(30) { (42...55).contains(self.seconds() ?? -1) }, "not playing from 0:43: \(seconds() ?? -1)")
    }

    // MARK: - Helpers

    /// Signs in on the second port, plays Big Buck Demo (item 19) from its saved 0:15 past its intro, then sends
    /// it to this TV at 0:43 and waits for the banner.
    private func playFilmWithAnOffer() {
        signInOnSecondPort()
        XCTAssertNotNil(mock("POST", "/mock/reset"), "no answer from the mock's second port")
        remote.press(.right)
        sleep(2)
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Big Buck Demo")).firstMatch
        XCTAssertTrue(moveFocus(.down, to: card, limit: 2), "focus: \(focusedLabel)")
        remote.press(.select)
        let resume = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", tr("Resume from %@").replacingOccurrences(of: " %@", with: ""))).firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 20), "no resume prompt")
        XCTAssertTrue(waitForFocus(resume), "focus: \(focusedLabel)")
        remote.press(.select)
        XCTAssertTrue(clock.waitForExistence(timeout: 30), "the player did not start")
        // Past the intro (0:18–0:30), whose Skip Intro pill holds the focus while it is up.
        XCTAssertTrue(wait(30) { (self.seconds() ?? 0) >= 31 }, "the film does not play: \(seconds() ?? -1)")
        // The app's event stream is open (it is, while the app is on screen).
        XCTAssertTrue(wait(20) { self.openStreams() >= 1 }, "the app has no event stream open")
        XCTAssertNotNil(mock("POST", "/mock/sendto/offer/5/19/43000"))
        XCTAssertTrue(hint.waitForExistence(timeout: 15), "no banner over the film")
        XCTAssertTrue(banner.exists)
        XCTAssertTrue(waitForEvent(5) { $0["method"] as? String == "GET" && $0["path"] as? String == "/api/sendto/pending" })
    }

    private func signInOnSecondPort() {
        app.launchArguments += ["-AntresolResetSession", "YES", "-AntresolServerURL", pairingServer, "-AppleLanguages", "(\(language))"]
        app.launch()
        XCTAssertTrue(app.staticTexts[tr("Sign in with your phone")].waitForExistence(timeout: 30), "no QR sign-in screen")
        XCTAssertTrue(waitForFocus(app.buttons[tr("Sign In with the Remote")]), "focus: \(focusedLabel)")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts[tr("Who's watching?")].waitForExistence(timeout: 30))
        sleep(2)
        remote.press(.right)
        remote.press(.select)
        XCTAssertTrue(app.buttons[tr("Details")].waitForExistence(timeout: 30))
        sleep(3)
    }

    private func seconds() -> Int? {
        (clock.value as? String).flatMap(Int.init)
    }

    private func openStreams() -> Int {
        guard let data = mock("GET", "/mock/sse"),
              let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return 0 }
        return answer["streams"] as? Int ?? 0
    }

    private func wait(_ limit: TimeInterval, until condition: () -> Bool) -> Bool {
        let from = Date()
        while Date().timeIntervalSince(from) < limit {
            if condition() { return true }
            usleep(300_000)
        }
        return condition()
    }

    private func waitForEvent(_ limit: TimeInterval, _ match: @escaping ([String: Any]) -> Bool) -> Bool {
        wait(limit) { self.mockEvents().contains(where: match) }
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

    private var pairingServer: String {
        let parts = server.split(separator: ":")
        guard parts.count == 2, let port = Int(parts[1]) else { return server }
        return "\(parts[0]):\(port + 1)"
    }

    /// The app's text for `key` in the language the test runs in.
    private func tr(_ key: String) -> String {
        guard language != "en" else { return key }
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("AntresolTV/Resources/\(language).lproj/Localizable.strings").path
        return (NSDictionary(contentsOfFile: path) as? [String: String])?[key] ?? key
    }

    private func waitForFocus(_ element: XCUIElement, seconds: Int = 5) -> Bool {
        for _ in 0..<(seconds * 2) {
            if element.exists && element.hasFocus { return true }
            usleep(500_000)
        }
        return element.exists && element.hasFocus
    }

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

    private func snapshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
