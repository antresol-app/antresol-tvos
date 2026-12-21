import XCTest
@testable import AntresolKit

final class ZapPacingTests: XCTestCase {
    private let start = ContinuousClock.now

    func testASinglePressTunesAtOnce() {
        var pacing = ZapPacing()
        XCTAssertEqual(pacing.delay(at: start), .zero)
        // Long after the last one, a press is a single press again.
        XCTAssertEqual(pacing.delay(at: start + .seconds(5)), .zero)
    }

    func testAPressRightAfterAnotherWaits() {
        var pacing = ZapPacing()
        _ = pacing.delay(at: start)
        XCTAssertEqual(pacing.delay(at: start + .milliseconds(200)), ZapPacing.debounce)
        // Each press counts from the one before it, so a long run of them keeps waiting.
        XCTAssertEqual(pacing.delay(at: start + .milliseconds(700)), ZapPacing.debounce)
        XCTAssertEqual(pacing.delay(at: start + .milliseconds(1200)), ZapPacing.debounce)
        XCTAssertEqual(pacing.delay(at: start + .milliseconds(1200) + ZapPacing.window), .zero)
    }
}
