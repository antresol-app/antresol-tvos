import XCTest
@testable import AntresolKit

final class LaunchProfileTests: XCTestCase {
    /// All eight combinations of (setting, cold start, a restored profile), written out: it asks only with the
    /// setting on, at a cold start, over a restored profile.
    func testEveryCombination() {
        let table: [(setting: Bool, coldStart: Bool, hasProfile: Bool, asks: Bool)] = [
            (false, false, false, false),
            (false, false, true, false),
            (false, true, false, false),
            (false, true, true, false),   // the setting is off (the default)
            (true, false, false, false),
            (true, false, true, false),   // back from the background
            (true, true, false, false),   // no profile: the sign-in screen is shown anyway
            (true, true, true, true),
        ]
        for row in table {
            XCTAssertEqual(
                LaunchProfilePolicy.asks(setting: row.setting, coldStart: row.coldStart, hasProfile: row.hasProfile),
                row.asks,
                "setting \(row.setting), cold start \(row.coldStart), profile \(row.hasProfile)"
            )
        }
    }
}
