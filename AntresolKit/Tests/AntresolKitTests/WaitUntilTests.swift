import XCTest
@testable import AntresolKit

@MainActor
final class WaitUntilTests: XCTestCase {
    func testReturnsAtOnceWhenItAlreadyHolds() async {
        let start = ContinuousClock.now
        let held = await waitUntil(timeout: .seconds(5)) { true }
        XCTAssertTrue(held)
        XCTAssertLessThan(start.duration(to: .now), .seconds(1))
    }

    func testWaitsForTheConditionNotForTheTimeout() async {
        var polls = 0
        let start = ContinuousClock.now
        let held = await waitUntil(timeout: .seconds(5), step: .milliseconds(10)) {
            polls += 1
            return polls >= 4
        }
        XCTAssertTrue(held)
        XCTAssertEqual(polls, 4)
        XCTAssertLessThan(start.duration(to: .now), .seconds(2), "it waited out the timeout")
    }

    func testGivesUpAtTheTimeout() async {
        let start = ContinuousClock.now
        let held = await waitUntil(timeout: .milliseconds(200), step: .milliseconds(20)) { false }
        XCTAssertFalse(held)
        let took = start.duration(to: .now)
        XCTAssertGreaterThanOrEqual(took, .milliseconds(200))
        XCTAssertLessThan(took, .seconds(3))
    }

    func testACancelledTaskStopsWaiting() async {
        let task = Task { @MainActor in
            await waitUntil(timeout: .seconds(30), step: .milliseconds(10)) { false }
        }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        let start = ContinuousClock.now
        let held = await task.value
        XCTAssertFalse(held)
        XCTAssertLessThan(start.duration(to: .now), .seconds(2))
    }
}
