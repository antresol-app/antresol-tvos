import XCTest
@testable import AntresolKit

final class TVSignInContextTests: XCTestCase {
    private func memory() -> TVProfileMemory {
        let suite = "tv-context-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return TVProfileMemory(defaults: defaults)
    }

    private let family = Profile(id: 3, name: "Family", avatar: "grad-2", hasPassword: true, isFamily: true)
    private let openFamily = Profile(id: 3, name: "Family", avatar: "grad-2", hasPassword: false, isFamily: true)
    private let member = FamilySignInMember(id: 1, name: "Daria", avatar: "grad-1", hasPassword: true)
    private let openMember = FamilySignInMember(id: 5, name: "Lev", avatar: "grad-5", hasPassword: false)

    /// A new server starts clean: the mode it named last (or «Спрашивать»), away, and none of the old server's
    /// profiles or members, so the sweep and the member path never use another server's list.
    func testANewServerStartsClean() {
        let memory = memory()
        memory.setLastMode(.remember, serverId: "s-1")
        var old = TVSignInContext(serverId: "s-1", memory: memory)
        XCTAssertEqual(old.mode, .remember)
        old.isAwayFromHome = false
        old.profiles = [family]
        old.familyMembers = [member]
        let fresh = TVSignInContext(serverId: "s-2", memory: memory)
        XCTAssertEqual(fresh.mode, .ask, "never named: «Спрашивать»")
        XCTAssertTrue(fresh.isAwayFromHome)
        XCTAssertEqual(fresh.profiles, [])
        XCTAssertEqual(fresh.familyMembers, [])
        XCTAssertEqual(TVSignInContext(serverId: nil, memory: memory).mode, .legacy)
    }

    /// The member path: a member with a password, and at home or a Family with its own password.
    func testMemberPath() {
        var context = TVSignInContext(mode: .ask)
        context.familyMembers = [member, openMember]
        context.isAwayFromHome = false
        XCTAssertTrue(context.offersMemberPassword(for: family))
        XCTAssertTrue(context.offersMemberPassword(for: openFamily))
        context.isAwayFromHome = true
        XCTAssertTrue(context.offersMemberPassword(for: family))
        XCTAssertFalse(context.offersMemberPassword(for: openFamily), "away, a Family without a password offers no member's")
        context.familyMembers = [openMember]
        XCTAssertFalse(context.offersMemberPassword(for: family), "no member with a password")
        context.familyMembers = [member]
        XCTAssertFalse(context.offersMemberPassword(for: Profile(id: 1, name: "Daria", avatar: "grad-1", hasPassword: true)), "not a Family")
    }

    /// An older core ignores `userId`: an approval for another profile is not one for the bound code.
    func testApprovalMustBeForTheTarget() {
        let daria = User(id: 1, name: "Daria", avatar: "grad-1", hasPassword: true)
        let approved = PairingState.approved(token: "tok", user: daria)
        XCTAssertEqual(approved.approval(boundTo: 1)?.user.id, 1)
        XCTAssertEqual(approved.approval(boundTo: nil)?.token, "tok", "an unbound code takes whoever approves")
        XCTAssertNil(approved.approval(boundTo: 4))
        XCTAssertNil(PairingState.denied.approval(boundTo: nil))
    }

    /// The token of an approval for another profile is revoked; the right profile's is kept, and nothing else is revoked.
    func testApprovalForAnotherProfileIsRevoked() async {
        let daria = User(id: 1, name: "Daria", avatar: "grad-1", hasPassword: true)
        let approved = PairingState.approved(token: "tok-daria", user: daria)
        var revoked: [String] = []
        let other = await approved.approval(boundTo: 4) { revoked.append($0) }
        XCTAssertNil(other)
        XCTAssertEqual(revoked, ["tok-daria"])
        revoked = []
        let own = await approved.approval(boundTo: 1) { revoked.append($0) }
        XCTAssertEqual(own?.token, "tok-daria")
        XCTAssertEqual(revoked, [])
        _ = await PairingState.denied.approval(boundTo: 4) { revoked.append($0) }
        XCTAssertEqual(revoked, [], "a denial has no token to revoke")
    }
}
