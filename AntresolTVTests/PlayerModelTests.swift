import AVFoundation
import AntresolKit
import XCTest
@testable import AntresolTV

/// The player models against `scripts/mock-server.py`: its second port (which keeps its requests), started with
/// `--addons` and named by `ANTRESOL_UNIT_MOCK` (`127.0.0.1:8442` for `--port 8441`). The players are muted.
@MainActor
final class PlayerModelTests: XCTestCase {
    var server = ""
    var appState: AppState!
    let coordinator = PlaybackCoordinator()

    override func setUp() async throws {
        let named = ProcessInfo.processInfo.environment["ANTRESOL_UNIT_MOCK"]
        try XCTSkipUnless(named != nil, "needs scripts/mock-server.py --addons and ANTRESOL_UNIT_MOCK")
        server = named ?? ""
        _ = try await mock("POST", "/mock/reset")
        // the picks a player remembers: each test starts without them
        for key in ["player.quality", "player.subtitleLanguage", "player.audioLanguage"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "app.antresol.tv.unit-tests"))
        defaults.removePersistentDomain(forName: "app.antresol.tv.unit-tests")
        appState = AppState(settings: AppSettings(defaults: defaults, keychain: Keychain(service: "app.antresol.tv.unit-tests")))
        try await appState.connect(to: "http://\(server)")
    }

    // MARK: - A stream of an addon's way

    func testAnotherQualityLeavesAPausedStreamPaused() async throws {
        let model = try await startStreamWay()
        model.player.pause()
        let old = model.player.currentItem
        model.selectQuality("720")
        try await wait("the new stream") {
            !model.isSwitching && model.player.currentItem !== old && model.player.currentItem?.status == .readyToPlay
        }
        // the seek to the position ends a moment after the item is ready, and playing would start then
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(model.player.rate, 0, "the paused stream started playing")
        await model.stop()
    }

    func testClosingDuringARestartReleasesTheNewSession() async throws {
        let model = try await startStreamWay()
        _ = try await mock("POST", "/mock/slow-run/2")
        let runs = try await count("POST", "/api/addons/alpha/x/app/run")
        model.selectQuality("720")
        try await wait("the run for the new stream") { try await count("POST", "/api/addons/alpha/x/app/run") > runs }
        await model.stop()
        // `s1` played; `s2` is what the run in flight answers, after the player closed
        try await wait("the release of the new session") { try await count("DELETE", "/api/addons/alpha/x/app/play/s2") > 0 }
    }

    func testAnInputStreamGivesUpItsHLSSessionInTheBackground() async throws {
        _ = try await mock("POST", "/mock/input-hls")
        let model = WayPlayerModel(request: wayRequest(.input("0f1e2d3c4b5a69788796a5b4c3d2e1f0")))
        model.player.isMuted = true
        await model.start(appState: appState, coordinator: coordinator)
        try await wait("the stream") { model.state == .playing && model.player.timeControlStatus == .playing }

        await model.suspend()
        try await wait("the release of the HLS session") { try await count("DELETE", "/api/hls/mockinput") == 1 }

        let asked = try await count("POST", "/api/play/input/0f1e2d3c4b5a69788796a5b4c3d2e1f0")
        let old = model.player.currentItem
        await model.resumeFromBackground()
        let again = try await count("POST", "/api/play/input/0f1e2d3c4b5a69788796a5b4c3d2e1f0")
        XCTAssertGreaterThan(again, asked, "no new session after coming back")
        try await wait("the new item") { model.player.currentItem !== old && model.player.currentItem?.status == .readyToPlay }
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(model.player.rate, 0, "it came back playing")
        await model.stop()
    }

    // MARK: - A live channel

    func testASourceStillConnectingInTheBackgroundIsNotMarkedBad() async throws {
        _ = try await mock("POST", "/mock/external-audio")
        _ = try await mock("POST", "/mock/stall-provider/40")
        // 201: its first source is the provider's own stream, then the server's relay
        let list = try await XCTUnwrap(appState.client).channels()
        let channel = try XCTUnwrap(list.channels.first { $0.id == 201 })
        UserDefaults.standard.removeObject(forKey: "tv.external.badSources.201")
        let model = LivePlayerModel(request: .init(channel: channel, channels: list.channels, filter: .all))
        model.players.forEach { $0.isMuted = true }
        model.start(appState: appState, coordinator: coordinator)
        try await wait("the first source") { model.players.contains { $0.currentItem != nil } }
        let source = try XCTUnwrap(model.externalSources.first)

        model.suspend()
        // past the 20 s a source has to start
        try await Task.sleep(for: .seconds(23))

        XCTAssertFalse(ExternalSourceMemory().isBad(source, channel: 201), "the source was marked bad")
        XCTAssertEqual(model.externalAttempt, 0, "the next source was tried")
        XCTAssertTrue(model.players.allSatisfy { $0.currentItem == nil }, "a stream was loaded in the background")
        model.stop()
    }

    // MARK: - Helpers

    func wayRequest(_ source: PlaybackCoordinator.WayRequest.Source, run: WayRunRequest? = nil) -> PlaybackCoordinator.WayRequest {
        let way = AddonWay(addonId: "alpha", way: AppWay(id: "go", label: "Watch here"))
        let target = WayTarget(kind: "movie", tmdbId: 603, inLibrary: false)
        let launch = WayLaunch(way: way, target: target, card: Card(id: 0, kind: .movie, title: "Sample Film"))
        return .init(launch: launch, source: source, run: run ?? WayRunRequest(way: "go", target: target))
    }

    /// The addon's own stream `s1`, playing.
    func startStreamWay() async throws -> WayPlayerModel {
        let target = WayTarget(kind: "movie", tmdbId: 603, inLibrary: false)
        let run = WayRunRequest(way: "go", target: target, ref: "mirror-1:1080")
        let client = try XCTUnwrap(appState.client)
        guard case .play(var play) = try await client.wayRun(addon: "alpha", run) else {
            throw XCTSkip("the mock did not answer a stream")
        }
        // the mock names no ref, and only a stream with one offers another quality
        play.ref = run.ref
        let model = WayPlayerModel(request: wayRequest(.stream(play), run: run))
        model.player.isMuted = true
        await model.start(appState: appState, coordinator: coordinator)
        try await wait("the stream") { model.state == .playing && model.player.timeControlStatus == .playing }
        return model
    }

    func wait(_ what: String, seconds: Double = 30, until done: () async throws -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while try await !done() {
            guard Date() < end else {
                XCTFail("timed out waiting for \(what)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// The requests the mock has had so far.
    func events() async throws -> [[String: Any]] {
        try JSONSerialization.jsonObject(with: try await mock("GET", "/mock/events")) as? [[String: Any]] ?? []
    }

    func count(_ method: String, _ path: String) async throws -> Int {
        let events = try JSONSerialization.jsonObject(with: try await mock("GET", "/mock/events")) as? [[String: Any]]
        return (events ?? []).filter { $0["method"] as? String == method && $0["path"] as? String == path }.count
    }

    func mock(_ method: String, _ path: String) async throws -> Data {
        var request = URLRequest(url: try XCTUnwrap(URL(string: "http://\(server)\(path)")))
        request.httpMethod = method
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, "\(method) \(path)")
        return data
    }
}
