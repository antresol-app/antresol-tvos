import XCTest
@testable import AntresolKit

final class BudgetedCollectionTests: XCTestCase {
    func testEverythingThatFitsTheBudgetIsCollectedWithoutWaitingItOut() async {
        let start = ContinuousClock.now
        let result = await collect([1, 2, 3, 4, 5], atMost: 2, until: start + .seconds(20)) { key -> Int? in
            key == 3 ? nil : key * 10
        }
        XCTAssertEqual(result, [1: 10, 2: 20, 4: 40, 5: 50])
        XCTAssertLessThan(start.duration(to: .now), .seconds(5))
    }

    func testTheBudgetEndsTheWait() async {
        let start = ContinuousClock.now
        let result = await collect([1, 2, 3, 4], atMost: 2, until: start + .milliseconds(300)) { key -> Int? in
            // 1 answers, the rest never do; a cancelled one says so.
            if key == 1 { return 1 }
            return (try? await Task.sleep(for: .seconds(60))) != nil ? key : nil
        }
        XCTAssertEqual(result, [1: 1])
        XCTAssertLessThan(start.duration(to: .now), .seconds(10))
    }

    func testNothingStartsAfterTheBudget() async {
        let result = await collect([1, 2], atMost: 2, until: .now - .seconds(1)) { key -> Int? in key }
        XCTAssertEqual(result, [:])
    }
}
