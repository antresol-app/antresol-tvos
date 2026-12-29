import AVFoundation
import AntresolKit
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
}
