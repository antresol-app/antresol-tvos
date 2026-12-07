import XCTest
@testable import AntresolKit

final class TVProfileMemoryTests: XCTestCase {
    private var suites: [String] = []

    override func tearDown() {
        for suite in suites { UserDefaults().removePersistentDomain(forName: suite) }
        suites = []
        super.tearDown()
    }

    private func defaults() -> UserDefaults {
        let suite = "tv-memory-\(UUID().uuidString)"
        suites.append(suite)
        return UserDefaults(suiteName: suite)!
    }

    private func memory() -> TVProfileMemory {
        TVProfileMemory(defaults: defaults())
    }

    func testRememberedProfilesArePerServer() {
        let memory = memory()
        XCTAssertEqual(memory.remembered(serverId: "s-1"), [])
        memory.remember(3, serverId: "s-1")
        memory.remember(5, serverId: "s-1")
        memory.remember(3, serverId: "s-2")
        XCTAssertEqual(memory.remembered(serverId: "s-1"), [3, 5])
        XCTAssertEqual(memory.remembered(serverId: "s-2"), [3])
        memory.forget(3, serverId: "s-1")
        XCTAssertEqual(memory.remembered(serverId: "s-1"), [5])
        XCTAssertEqual(memory.remembered(serverId: "s-2"), [3], "another server keeps its own")
    }

    func testLastKidIsNilUntilWrittenAndOutlivesForget() {
        let memory = memory()
        XCTAssertNil(memory.lastKid(serverId: "s-1"), "never recorded")
        memory.remember(4, serverId: "s-1")
        memory.setLastKid(true, serverId: "s-1")
        memory.forget(4, serverId: "s-1")
        XCTAssertEqual(memory.lastKid(serverId: "s-1"), true, "«Выйти» keeps where the TV came from")
        memory.setLastKid(false, serverId: "s-1")
        XCTAssertEqual(memory.lastKid(serverId: "s-1"), false)
        XCTAssertNil(memory.lastKid(serverId: "s-2"))
    }

    func testLastModePerServer() {
        let memory = memory()
        XCTAssertNil(memory.lastMode(serverId: "s-1"))
        memory.setLastMode(.remember, serverId: "s-1")
        XCTAssertEqual(memory.lastMode(serverId: "s-1"), .remember)
        memory.setLastMode(.ask, serverId: "s-1")
        XCTAssertEqual(memory.lastMode(serverId: "s-1"), .ask)
        XCTAssertNil(memory.lastMode(serverId: "s-2"))
    }

    func testKeys() {
        let defaults = defaults()
        let memory = TVProfileMemory(defaults: defaults)
        memory.remember(3, serverId: "s-1")
        memory.setLastKid(true, serverId: "s-1")
        memory.setLastMode(.remember, serverId: "s-1")
        XCTAssertNotNil(defaults.object(forKey: "tv.remembered.s-1"))
        XCTAssertEqual(defaults.object(forKey: "tv.lastKid.s-1") as? Bool, true)
        XCTAssertEqual(defaults.string(forKey: "tv.mode.s-1"), "remember")
    }
}
