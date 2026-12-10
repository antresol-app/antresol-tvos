@testable import AntresolKit
import XCTest

/// The app's event stream after a `401` that leaves the profile signed in: the restarts wait 1, 2, 4 … 60 s.
@MainActor
final class StreamRefusalsTests: XCTestCase {
    private let anna = APIClient(baseURL: URL(string: "http://127.0.0.1:1")!, token: "anna")
    private let boris = APIClient(baseURL: URL(string: "http://127.0.0.1:1")!, token: "boris")

    /// One restart as the app does it: the stream is opened again for the same client, then refused.
    private func refusedRestart(_ refusals: StreamRefusals) -> Duration {
        refusals.opening(for: anna)
        return refusals.nextWait()
    }

    func testConsecutiveRefusalsWaitLongerUpToAMinute() async {
        let refusals = StreamRefusals()
        let waits = (0..<9).map { _ in refusedRestart(refusals) }
        XCTAssertEqual(waits, [1, 2, 4, 8, 16, 32, 60, 60, 60].map { Duration.seconds($0) })
    }

    func testAConnectionStartsTheCountAgain() async {
        let refusals = StreamRefusals()
        for _ in 0..<4 { _ = refusedRestart(refusals) }
        refusals.connected()
        XCTAssertEqual(refusedRestart(refusals), .seconds(1))
        XCTAssertEqual(refusedRestart(refusals), .seconds(2))
    }

    func testAnotherProfileOrSignOutStartsTheCountAgain() async {
        let refusals = StreamRefusals()
        for _ in 0..<4 { _ = refusedRestart(refusals) }
        refusals.opening(for: boris)
        XCTAssertEqual(refusals.nextWait(), .seconds(1))
        _ = refusals.nextWait()
        refusals.opening(for: nil)
        XCTAssertEqual(refusedRestart(refusals), .seconds(1))
    }
}
