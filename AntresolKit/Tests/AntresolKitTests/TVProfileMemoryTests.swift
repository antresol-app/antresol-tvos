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

    private func user(_ id: Int, kid: Bool) -> User {
        User(id: id, name: kid ? "Kiddo" : "Pavel", avatar: "grad-1", hasPassword: !kid, isAdmin: false, isKid: kid)
    }

    /// Every signed-in transition (password, QR, a session restored at a cold start, `/api/me` again)
    /// records the profile and whether it is a kid's.
    func testActiveProfileIsRememberedWithItsKidFlag() {
        let memory = memory()
        memory.recordActive(user(4, kid: false), serverId: "s-1")
        XCTAssertEqual(memory.remembered(serverId: "s-1"), [4])
        XCTAssertEqual(memory.lastKid(serverId: "s-1"), false)
        memory.recordActive(user(2, kid: true), serverId: "s-1")
        XCTAssertEqual(memory.remembered(serverId: "s-1"), [2, 4])
        XCTAssertEqual(memory.lastKid(serverId: "s-1"), true)
    }

    /// Review Focus 6: a kid's session restored at a cold start (signed in before the app knew the flag) sets the guard.
    func testRestoredKidSessionSetsGuard() {
        let memory = memory()
        XCTAssertNil(memory.lastKid(serverId: "s-1"), "signed in before the flag existed")
        memory.recordActive(user(2, kid: true), serverId: "s-1") // restoreProfile(on:coldStart:)
        let from = ProfileGate.fromKid(sessionIsKid: nil, storedLastKid: memory.lastKid(serverId: "s-1"), hasStoredTokens: false)
        XCTAssertTrue(from)
        let adult = Profile(id: 5, name: "Konstantin", avatar: "grad-2", hasPassword: false)
        XCTAssertEqual(ProfileGate.need(target: adult, mode: .remember, fromKid: from, hasStoredToken: true, hasPasswordMembers: false),
                       .confirm(password: false), "a passwordless adult after a kid: QR only")
    }

    /// Review Focus 6: «Выйти» after the restored kid's session keeps the guard; an adult with a stored token asks.
    func testSignOutAfterRestoreKeepsGuard() {
        let memory = memory()
        memory.recordActive(user(2, kid: true), serverId: "s-1")
        memory.forget(2, serverId: "s-1") // signOut
        XCTAssertEqual(memory.remembered(serverId: "s-1"), [])
        let from = ProfileGate.fromKid(sessionIsKid: nil, storedLastKid: memory.lastKid(serverId: "s-1"), hasStoredTokens: false)
        let adult = Profile(id: 4, name: "Pavel", avatar: "grad-1", hasPassword: true)
        XCTAssertEqual(ProfileGate.need(target: adult, mode: .remember, fromKid: from, hasStoredToken: true, hasPasswordMembers: false),
                       .confirm(password: true))
    }

    /// A clean start for the UI tests: the server's profiles, flag and mode go; another server's stay.
    func testResetForgetsOneServer() {
        let memory = memory()
        memory.recordActive(user(2, kid: true), serverId: "s-1")
        memory.setLastMode(.remember, serverId: "s-1")
        memory.remember(3, serverId: "s-2")
        memory.reset(serverId: "s-1")
        XCTAssertEqual(memory.remembered(serverId: "s-1"), [])
        XCTAssertNil(memory.lastKid(serverId: "s-1"))
        XCTAssertNil(memory.lastMode(serverId: "s-1"))
        XCTAssertEqual(memory.remembered(serverId: "s-2"), [3])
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
