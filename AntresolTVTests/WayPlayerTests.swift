import AVFoundation
import AVKit
import AntresolKit
import SwiftUI
import XCTest
@testable import AntresolTV

/// The player of an addon's way, and what both video players tell the info panel.
extension PlayerModelTests {
    // MARK: - A stream of an addon's way

    func testWhatIsDoneWhileAnotherQualityOfAWayLoadsIsKept() async throws {
        let model = try await startStreamWay()
        _ = try await mock("POST", "/mock/slow-run/2")
        let runs = try await count("POST", "/api/addons/alpha/x/app/run")
        let old = model.player.currentItem
        model.selectQuality("720")
        try await wait("the run for the new stream") { try await count("POST", "/api/addons/alpha/x/app/run") > runs }
        model.player.pause()
        await model.player.seek(to: CMTime(seconds: 30, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        try await wait("the new stream") {
            !model.isSwitching && model.player.currentItem !== old && model.player.currentItem?.status == .readyToPlay
        }
        try await wait("the place scrubbed to") { abs((model.position ?? 0) - 30) < 1.5 }
        XCTAssertEqual(model.player.rate, 0, "the pause made while it loaded is lost")
        await model.stop()
    }

    func testAnInputWhoseSavedPositionIsNotToldDoesNotPlayFromTheStart() async throws {
        _ = try await mock("POST", "/mock/fail-input-info")
        let id = "0f1e2d3c4b5a69788796a5b4c3d2e1f0"
        let model = WayPlayerModel(request: wayRequest(.input(id)))
        model.player.isMuted = true
        await model.start(appState: appState, coordinator: coordinator)
        guard case .failed = model.state else { return XCTFail("it played without the saved position: \(model.state)") }
        let infos = try await count("GET", "/api/play/input/\(id)")
        await model.retry()
        try await wait("the stream") { model.state == .playing }
        let again = try await count("GET", "/api/play/input/\(id)")
        XCTAssertGreaterThan(again, infos, "Try Again did not ask for the saved position")
        await model.stop()
    }

    // MARK: - From the beginning

    func testAResumedInputStreamStartsOverFromTheBeginning() async throws {
        _ = try await mock("POST", "/mock/resume-hls/20")
        let model = try await startInputWay()
        XCTAssertTrue(model.canStartOver, "a stream that begins 20 s in offers no way back")
        XCTAssertGreaterThan(model.position ?? 0, 19)
        // the voice and the subtitles picked
        let old = try XCTUnwrap(model.player.currentItem)
        let group = try await old.asset.loadMediaSelectionGroup(for: .audible)
        let voices = try XCTUnwrap(group)
        old.select(try XCTUnwrap(voices.options.first { $0.extendedLanguageTag == "fr" }), in: voices)
        try await wait("the voice picked") { try await heardLanguage(model) == "fr" }
        model.selectSubtitle(0)

        model.startOver()
        try await waitForNewStream(model, after: old)
        XCTAssertLessThan(model.position ?? 99, 10, "it did not start from the beginning")
        XCTAssertFalse(model.canStartOver, "it is at the beginning now")
        try await wait("the voice picked before") { try await heardLanguage(model) == "fr" }
        XCTAssertEqual(model.subtitleIndex, 0, "the subtitles are lost")
        let path = "/api/play/input/\(Self.input)"
        let asked = try await bodies("POST", path)
        XCTAssertEqual(asked.last?["startSec"] as? Double, 0)

        model.player.pause()
        try await wait("the new place saved") {
            try await (bodies("PUT", path + "/progress").last?["positionMs"] as? Int ?? .max) < 12_000
        }
        await model.stop()
    }

    func testAResumedAddonStreamStartsOverInItsQualityWithItsSubtitles() async throws {
        _ = try await mock("POST", "/mock/resume-hls/20")
        let model = try await startStreamWay()
        XCTAssertTrue(model.canStartOver, "a stream that begins 20 s in offers no way back")
        // the second of two English tracks: the language alone would pick the first
        model.selectSubtitle(1)
        let old = model.player.currentItem

        model.startOver()
        try await waitForNewStream(model, after: old)
        XCTAssertLessThan(model.position ?? 99, 10, "it did not start from the beginning")
        XCTAssertFalse(model.canStartOver)
        XCTAssertEqual(model.subtitleIndex, 1, "the subtitles picked are not the ones shown")
        let run = try await bodies("POST", "/api/addons/alpha/x/app/run").last
        XCTAssertEqual(run?["startSec"] as? Double, 0)
        XCTAssertEqual(run?["ref"] as? String, "mirror-1:1080", "another quality than the one that played")

        model.player.pause()
        try await wait("the new place saved") {
            let last = try await bodies("PUT", "/api/addons/alpha/x/app/progress").last
            return last?["session"] as? String == "s2" && (last?["positionMs"] as? Int ?? .max) < 12_000
        }
        await model.stop()
    }

    /// The info panel has a «From Beginning» of the system's own, which goes to where the stream was resumed: for such
    /// a stream «Start Over» stands there, as in the transport bar, and the system's one comes back after it.
    func testTheInfoPanelOfAResumedStreamStartsOverToo() async throws {
        let startOver = String(localized: "Start Over", bundle: .localized)

        _ = try await mock("POST", "/mock/resume-hls/20")
        let resumed = try await showPlayer()
        try await wait("«Start Over» in the info panel") { resumed.player.infoViewActions.map(\.title) == [startOver] }
        XCTAssertTrue(resumed.player.transportBarCustomMenuItems.contains { $0.title == startOver })
        try XCTUnwrap(resumed.player.infoViewActions.first).performWithSender(nil, target: nil)
        try await wait("the system's own action back") {
            let titles = resumed.player.infoViewActions.map(\.title)
            return !titles.isEmpty && !titles.contains(startOver)
        }
        XCTAssertFalse(resumed.player.transportBarCustomMenuItems.contains { $0.title == startOver })
        let asked = try await bodies("POST", "/api/play/input/\(Self.input)")
        XCTAssertEqual(asked.last?["startSec"] as? Double, 0, "chosen there, it did not start from the beginning")
        resumed.window.rootViewController = nil

        _ = try await mock("POST", "/mock/reset")
        let whole = try await showPlayer()
        try await wait("the stream") { whole.player.player?.timeControlStatus == .playing }
        XCTAssertFalse(whole.player.transportBarCustomMenuItems.contains { $0.title == startOver })
        XCTAssertFalse(whole.player.infoViewActions.isEmpty, "the system's own action is gone")
        XCTAssertFalse(whole.player.infoViewActions.contains { $0.title == startOver })
        whole.window.rootViewController = nil
    }

    // MARK: - Picks made while a stream loads

    func testTheLastQualityPickedWhileAStreamLoadsWins() async throws {
        let model = try await startStreamWay()
        XCTAssertFalse(model.canStartOver, "the player rewinds this one itself")
        _ = try await mock("POST", "/mock/slow-run/2")
        let runs = try await count("POST", "/api/addons/alpha/x/app/run")
        let old = model.player.currentItem
        model.selectQuality("720")
        try await wait("the run for the new stream") { try await count("POST", "/api/addons/alpha/x/app/run") > runs }
        // back to the one still on screen: that is a pick too
        model.selectQuality("1080")
        try await waitForNewStream(model, after: old)
        XCTAssertEqual(model.qualityChoice?.current, "1080", "the first pick won")
        let asked = try await bodies("POST", "/api/addons/alpha/x/app/run").last
        XCTAssertEqual(asked?["quality"] as? String, "1080")
        try await wait("the release of the stream never shown") {
            try await count("DELETE", "/api/addons/alpha/x/app/play/s2") > 0
        }
        await model.stop()
    }

    func testStartingOverWhileAnotherQualityLoadsKeepsBothPicks() async throws {
        _ = try await mock("POST", "/mock/resume-hls/20")
        let model = try await startStreamWay()
        _ = try await mock("POST", "/mock/slow-run/2")
        let runs = try await count("POST", "/api/addons/alpha/x/app/run")
        let old = model.player.currentItem
        model.selectQuality("720")
        try await wait("the run for the new stream") { try await count("POST", "/api/addons/alpha/x/app/run") > runs }
        model.startOver()
        try await waitForNewStream(model, after: old)
        XCTAssertEqual(model.qualityChoice?.current, "720")
        XCTAssertLessThan(model.position ?? 99, 10, "«Start Over» was dropped")
        await model.stop()
    }

    func testTheLastDialogueSwitchWhileAStreamLoadsWins() async throws {
        _ = try await mock("POST", "/mock/resume-hls/20")
        let model = try await startInputWay()
        let path = "/api/play/input/\(Self.input)"
        let asks = try await count("POST", path)
        model.selectDialogue(true)
        try await wait("the request for the new stream") { try await count("POST", path) > asks }
        model.selectDialogue(false)
        try await wait("the new stream") { !model.isSwitching }
        let last = try await bodies("POST", path).last
        XCTAssertEqual(last?["enhanceDialogue"] as? String, "off", "the first switch won")
        XCTAssertEqual(model.dialogue?.on, false)
        await model.stop()
    }

    // MARK: - The info panel

    func testTheInfoPanelShowsTheTitleNotTheGenres() async throws {
        let subtitle = { (items: [AVMetadataItem]) in items.first { $0.identifier == .iTunesMetadataTrackSubTitle }?.stringValue }
        let answer = try await mock("GET", "/api/items/19")
        var movie = try XCTUnwrap(JSONSerialization.jsonObject(with: answer) as? [String: Any])
        movie["subtitle"] = "Animation · Comedy"
        let film = try JSONDecoder().decode(ItemDetail.self, from: JSONSerialization.data(withJSONObject: movie))
        XCTAssertNil(subtitle(VideoPlayerModel.metadata(for: film)))
        XCTAssertEqual(VideoPlayerModel.metadata(for: film).first { $0.identifier == .commonIdentifierTitle }?.stringValue, film.title)
        movie["kind"] = "episode"
        movie["subtitle"] = "Test Show · S1, E1"
        let episode = try JSONDecoder().decode(ItemDetail.self, from: JSONSerialization.data(withJSONObject: movie))
        XCTAssertEqual(subtitle(VideoPlayerModel.metadata(for: episode)), "Test Show · S1, E1")

        XCTAssertNil(subtitle(WayPlayerModel.metadata(for: Card(id: 0, kind: .movie, title: "Film", subtitle: "Drama · Comedy"))))
        XCTAssertEqual(
            subtitle(WayPlayerModel.metadata(for: Card(id: 0, kind: .episode, title: "Pilot", subtitle: "Show · S1, E1"))),
            "Show · S1, E1"
        )
    }

    // MARK: - Helpers

    private static let input = "0f1e2d3c4b5a69788796a5b4c3d2e1f0"

    /// The stream of the addon's input player, playing.
    private func startInputWay() async throws -> WayPlayerModel {
        let model = WayPlayerModel(request: wayRequest(.input(Self.input)))
        model.player.isMuted = true
        await model.start(appState: appState, coordinator: coordinator)
        try await wait("the stream") { model.state == .playing && model.player.timeControlStatus == .playing }
        return model
    }

    private func waitForNewStream(_ model: WayPlayerModel, after old: AVPlayerItem?) async throws {
        try await wait("the new stream") {
            !model.isSwitching && model.player.currentItem !== old && model.player.currentItem?.status == .readyToPlay
                && model.player.timeControlStatus == .playing
        }
    }

    /// The input player's stream in the app's own player screen, on a window: what its `AVPlayerViewController` got.
    private func showPlayer() async throws -> (window: UIWindow, player: AVPlayerViewController) {
        try await show(WayPlayerView(request: wayRequest(.input(Self.input))))
    }

    /// `screen` on a window, and the `AVPlayerViewController` it comes to.
    func show(_ screen: some View) async throws -> (window: UIWindow, player: AVPlayerViewController) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: screen
            .environment(appState)
            .environment(AddonWays())
            .environment(coordinator))
        window.makeKeyAndVisible()
        var found: AVPlayerViewController?
        func search(_ controller: UIViewController) {
            if let player = controller as? AVPlayerViewController { found = player }
            controller.children.forEach(search)
        }
        try await wait("the player") {
            window.rootViewController.map(search)
            return found != nil
        }
        let player = try XCTUnwrap(found)
        player.player?.isMuted = true
        return (window, player)
    }

    /// The bodies of the requests the mock has had at `path`, the latest last.
    private func bodies(_ method: String, _ path: String) async throws -> [[String: Any]] {
        try await events().filter { $0["method"] as? String == method && $0["path"] as? String == path }.compactMap { event in
            (event["body"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        }
    }

    /// The language of the audio rendition the player plays.
    private func heardLanguage(_ model: WayPlayerModel) async throws -> String? {
        guard let item = model.player.currentItem, let group = try await item.asset.loadMediaSelectionGroup(for: .audible) else { return nil }
        return item.currentMediaSelection.selectedMediaOption(in: group)?.extendedLanguageTag
    }
}
