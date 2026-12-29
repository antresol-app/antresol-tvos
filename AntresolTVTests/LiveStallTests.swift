import AVFoundation
import AntresolKit
import XCTest
@testable import AntresolTV

/// The live player when its stream stalls.
extension PlayerModelTests {
    // MARK: - A live channel

    func testAChannelThatKeepsStallingEndsInTheErrorWithTryAgain() async throws {
        let list = try await XCTUnwrap(appState.client).channels()
        let channel = try XCTUnwrap(list.channels.first { !$0.external })
        let model = LivePlayerModel(request: .init(channel: channel, channels: list.channels, filter: .all))
        model.players.forEach { $0.isMuted = true }
        model.start(appState: appState, coordinator: coordinator)
        try await wait("the channel") { model.state == .playing }
        for stall in 1...2 {
            model.stalled()
            try await wait("the channel after stall \(stall)") { model.state == .playing }
        }
        model.stalled()
        guard case .failed = model.state else { return XCTFail("the third stall left the picture frozen: \(model.state)") }

        model.retry()
        try await wait("the channel again") { model.state == .playing }
        model.stalled()
        try await wait("the count to start anew") { model.state == .playing }

        model.togglePause()
        XCTAssertNotNil(model.pausedAt)
        model.retry()
        XCTAssertNil(model.pausedAt, "a new stream is not a paused one: stalls must be watched")
        model.stop()
    }
}
