import XCTest
@testable import AntresolKit

final class StallRecoveriesTests: XCTestCase {
    func testTwiceAChannelThenNoMore() {
        var stalls = StallRecoveries()
        XCTAssertTrue(stalls.reopen())
        XCTAssertTrue(stalls.reopen())
        XCTAssertFalse(stalls.reopen())
    }

    func testAStretchOfPlaybackStartsTheCountAnew() {
        var stalls = StallRecoveries()
        _ = stalls.reopen()
        _ = stalls.reopen()
        stalls.playing(at: 100)
        stalls.playing(at: 150)
        stalls.interrupted(at: 100 + StallRecoveries.healthyStretch)
        XCTAssertTrue(stalls.reopen())
    }

    func testAShortStretchDoesNot() {
        var stalls = StallRecoveries()
        _ = stalls.reopen()
        _ = stalls.reopen()
        stalls.playing(at: 100)
        stalls.interrupted(at: 130)
        stalls.playing(at: 140)
        stalls.interrupted(at: 170)
        XCTAssertFalse(stalls.reopen())
    }
}
