import AVKit
import AntresolKit
import SwiftUI
import XCTest
@testable import AntresolTV

/// The film player: what is done while a stream loads, what is saved, what stays on the picture.
extension PlayerModelTests {
    // MARK: - A film: a new stream while one plays

    func testWhatIsDoneWhileANewQualityLoadsIsKept() async throws {
        let model = try await startFilm()
        _ = try await mock("POST", "/mock/slow-play/2")
        let asked = try await playBodies().count
        let old = model.player.currentItem
        model.selectQuality(.p720)
        try await wait("the request for the new stream") { try await playBodies().count > asked }
        model.player.pause()
        await scrub(model, to: 40)
        try await wait("the new stream") {
            !model.isSwitching && model.player.currentItem !== old && model.player.currentItem?.status == .readyToPlay
        }
        try await wait("the place scrubbed to") { abs((model.filePositionForTests ?? 0) - 40) < 1.5 }
        XCTAssertEqual(model.player.rate, 0, "the pause made while it loaded is lost")
        let last = try await playBodies().last
        XCTAssertEqual(last?["quality"] as? String, "720")
        await model.stop()
    }

    func testASeekWhileANewQualityLoadsKeepsTheQuality() async throws {
        _ = try await mock("POST", "/mock/play-hls")
        let model = try await startFilm()
        _ = try await mock("POST", "/mock/slow-play/2")
        let asked = try await playBodies().count
        model.selectQuality(.p720)
        try await wait("the request for the new stream") { try await playBodies().count > asked }
        await scrub(model, to: 40)
        // every request the change and the seek make has been answered
        var seen = 0
        try await wait("the streams to settle") {
            let now = try await playBodies().count
            defer { seen = now }
            return now == seen && !model.isSwitching && model.player.currentItem?.status == .readyToPlay
        }
        let last = try await playBodies().last
        XCTAssertEqual(last?["quality"] as? String, "720", "the stream on screen is the old pick's")
        XCTAssertEqual(last?["startSec"] as? Double ?? 0, 40, accuracy: 0.5)
        await model.stop()
    }

    func testLeavingWhileAFarSeekLoadsSavesItsTarget() async throws {
        _ = try await mock("POST", "/mock/play-hls")
        let model = try await startFilm()
        _ = try await mock("POST", "/mock/slow-play/3")
        let asked = try await playBodies().count
        await scrub(model, to: 40)
        try await wait("the request for the new stream") { try await playBodies().count > asked }
        await model.stop()
        let saved = try await events().filter { $0["method"] as? String == "PUT" && $0["path"] as? String == "/api/progress/19" }
            .compactMap { $0["positionMs"] as? Int }
        XCTAssertEqual(Double(saved.last ?? 0), 40_000, accuracy: 3_000, "saved: \(saved)")
    }

    func testAPickMadeWhileAFailingOneIsAskedForIsAskedForNext() async throws {
        let model = try await startFilm()
        _ = try await mock("POST", "/mock/slow-play/2")
        _ = try await mock("POST", "/mock/fail-play")
        let asked = try await playBodies().count
        model.selectQuality(.p720)
        try await wait("the request that fails") { try await playBodies().count > asked }
        model.selectAudio(2)
        try await wait("the request for the audio") { try await playBodies().count > asked + 1 && !model.isSwitching }
        let last = try await playBodies().last
        XCTAssertEqual(last?["audioIndex"] as? Int, 2)
        XCTAssertNotEqual(last?["quality"] as? String, "720", "the failed pick was asked for again")
        await model.stop()
    }

    func testNextEpisodeDuringAReloadKeepsTheSpinnerUntilItPlays() async throws {
        let model = VideoPlayerModel(request: .init(card: Card(id: 4, kind: .episode, title: "Episode"), start: .beginning))
        model.player.isMuted = true
        await model.start(appState: appState, coordinator: coordinator)
        try await wait("the next episode's offer") { model.player.currentItem?.nextContentProposal != nil }
        _ = try await mock("POST", "/mock/slow-play/2")
        let asked = try await playBodies().count
        model.selectQuality(.p720)
        try await wait("the request for the new stream") { try await playBodies().count > asked }
        // the next episode's stream is still on its way when the old request is answered
        _ = try await mock("POST", "/mock/slow-play/6")
        let old = model.player.currentItem
        model.acceptUpNext()
        try await wait("the spinner to go") { !model.isSwitching }
        XCTAssertNotNil(model.player.currentItem, "the spinner went with nothing loaded")
        XCTAssertFalse(model.player.currentItem === old)
        await model.stop()
    }

    func testAFailedSubtitleNoticeGoesAway() async throws {
        _ = try await mock("POST", "/mock/fail-subtitles")
        let model = try await startFilm()
        let track = try XCTUnwrap(model.menus.subtitles.first { $0.isText })
        model.selectSubtitle(track.index)
        try await wait("the notice") { model.notice != nil }
        try await wait("the notice to go", seconds: 12) { model.notice == nil }
        model.selectSubtitle(nil)
        await model.stop()
    }

    // MARK: - From the beginning

    /// The system's «From Beginning» goes to where the player's item starts: a film resumed in a stream the server is
    /// still making starts there, so the app's «Start Over», from the film's beginning, stands in its place.
    func testTheInfoPanelOfAResumedFilmStartsOverFromTheFilmsBeginning() async throws {
        let startOver = String(localized: "Start Over", bundle: .localized)
        _ = try await mock("POST", "/mock/play-hls")
        let request = PlaybackCoordinator.Request(card: Card(id: 19, kind: .movie, title: "Sample Film"), start: .at(20))
        let shown = try await show(VideoPlayerView(request: request))
        try await wait("«Start Over» in the info panel") { shown.player.infoViewActions.map(\.title) == [startOver] }
        try await wait("the resumed film") { shown.player.player?.timeControlStatus == .playing }
        let asked = try await playBodies().count

        try XCTUnwrap(shown.player.infoViewActions.first).performWithSender(nil, target: nil)
        try await wait("the system's own action back") {
            let titles = shown.player.infoViewActions.map(\.title)
            return !titles.isEmpty && !titles.contains(startOver)
        }
        let bodies = try await playBodies()
        XCTAssertGreaterThan(bodies.count, asked)
        XCTAssertEqual(bodies.last?["startSec"] as? Double, 0)
        try await wait("the film from its beginning") {
            shown.player.player?.timeControlStatus == .playing && (shown.player.player?.currentTime().seconds ?? 99) < 10
        }
        shown.window.rootViewController = nil
    }

    // MARK: - Helpers

    /// The sample film from its beginning, playing.
    private func startFilm() async throws -> VideoPlayerModel {
        let model = VideoPlayerModel(request: .init(card: Card(id: 19, kind: .movie, title: "Sample Film"), start: .beginning))
        model.player.isMuted = true
        await model.start(appState: appState, coordinator: coordinator)
        try await wait("the film") { model.state == .playing && model.player.timeControlStatus == .playing }
        return model
    }

    /// A transport-bar seek to `seconds`, as the system player makes it: it asks the model, then seeks where told.
    private func scrub(_ model: VideoPlayerModel, to seconds: Double) async {
        let asked = CMTime(seconds: seconds, preferredTimescale: 600)
        let target = model.resolveUserSeek(from: model.player.currentTime(), to: asked)
        guard target == asked else { return }
        await model.player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// The bodies of the `POST /api/play/{file}` requests so far.
    private func playBodies() async throws -> [[String: Any]] {
        try await events().filter { $0["method"] as? String == "POST" && ($0["path"] as? String)?.hasPrefix("/api/play/") == true }
            .compactMap { ($0["body"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } }
    }
}
