import XCTest
@testable import AntresolKit

/// When a TV profile switch needs a confirmation (QR, and whether «Ввести пароль» is offered).
final class ProfileGateTests: XCTestCase {
    private func profile(password: Bool, kid: Bool = false, family: Bool = false) -> Profile {
        Profile(id: 7, name: "Pavel", avatar: "grad-1", hasPassword: password, isFamily: family, isKid: kid)
    }

    private func need(_ target: Profile, _ mode: TVSignInMode, fromKid: Bool, token: Bool, members: Bool = false) -> ProfileGate.Need {
        ProfileGate.need(target: target, mode: mode, fromKid: fromKid, hasStoredToken: token, hasPasswordMembers: members)
    }

    /// The rows the review asks for by name.
    func testRequiredRows() {
        XCTAssertEqual(need(profile(password: false), .remember, fromKid: true, token: false), .confirm(password: false),
                       "remember: kid → adult without a password asks by QR only")
        XCTAssertEqual(need(profile(password: true), .remember, fromKid: true, token: true), .confirm(password: true),
                       "remember: kid → adult with a password and a stored token still asks")
        XCTAssertEqual(need(profile(password: true), .remember, fromKid: false, token: true), .none,
                       "remember: Family (with kids) → adult with a token: the Family is not a kid side")
        XCTAssertEqual(need(profile(password: false), .ask, fromKid: true, token: false), .none,
                       "ask: kid → adult without a password opens in one press, as today")
    }

    /// «Спрашивать» and the old core: a password asks, nothing else matters.
    func testAskAndLegacyFollowThePasswordOnly() {
        for mode in [TVSignInMode.ask, .legacy] {
            for password in [false, true] {
                for kid in [false, true] {
                    for family in [false, true] {
                        for fromKid in [false, true] {
                            for token in [false, true] {
                                for members in [false, true] {
                                    let got = need(profile(password: password, kid: kid, family: family), mode,
                                                   fromKid: fromKid, token: token, members: members)
                                    XCTAssertEqual(got, password ? .confirm(password: true) : .none,
                                                   "\(mode) password=\(password) kid=\(kid) family=\(family) fromKid=\(fromKid) token=\(token) members=\(members)")
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// «Помнить всех»: every combination, one row each.
    func testRememberTable() {
        struct Row { var fromKid: Bool; var kid: Bool; var family: Bool; var password: Bool; var token: Bool; var members: Bool; var want: ProfileGate.Need }
        let rows: [Row] = [
            // from a kid to an adult: always asks; the password only when the target has one
            Row(fromKid: true, kid: false, family: false, password: false, token: false, members: false, want: .confirm(password: false)),
            Row(fromKid: true, kid: false, family: false, password: false, token: true, members: false, want: .confirm(password: false)),
            Row(fromKid: true, kid: false, family: false, password: true, token: false, members: false, want: .confirm(password: true)),
            Row(fromKid: true, kid: false, family: false, password: true, token: true, members: false, want: .confirm(password: true)),
            // from a kid to a Family: a member's password counts when the Family has none
            Row(fromKid: true, kid: false, family: true, password: false, token: false, members: false, want: .confirm(password: false)),
            Row(fromKid: true, kid: false, family: true, password: false, token: true, members: true, want: .confirm(password: true)),
            Row(fromKid: true, kid: false, family: true, password: false, token: false, members: true, want: .confirm(password: true)),
            Row(fromKid: true, kid: false, family: true, password: true, token: true, members: false, want: .confirm(password: true)),
            // members count only for a Family
            Row(fromKid: true, kid: false, family: false, password: false, token: false, members: true, want: .confirm(password: false)),
            // from a kid to a kid: as anyone else
            Row(fromKid: true, kid: true, family: false, password: false, token: false, members: false, want: .none),
            Row(fromKid: true, kid: true, family: false, password: true, token: true, members: false, want: .none),
            Row(fromKid: true, kid: true, family: false, password: true, token: false, members: false, want: .confirm(password: true)),
            // not from a kid: only a password without a stored token asks
            Row(fromKid: false, kid: false, family: false, password: false, token: false, members: false, want: .none),
            Row(fromKid: false, kid: false, family: false, password: false, token: true, members: false, want: .none),
            Row(fromKid: false, kid: false, family: false, password: true, token: false, members: false, want: .confirm(password: true)),
            Row(fromKid: false, kid: false, family: false, password: true, token: true, members: false, want: .none),
            Row(fromKid: false, kid: true, family: false, password: true, token: false, members: false, want: .confirm(password: true)),
            Row(fromKid: false, kid: true, family: false, password: false, token: false, members: false, want: .none),
            Row(fromKid: false, kid: false, family: true, password: false, token: false, members: true, want: .none),
            Row(fromKid: false, kid: false, family: true, password: true, token: false, members: true, want: .confirm(password: true)),
            Row(fromKid: false, kid: false, family: true, password: true, token: true, members: true, want: .none),
        ]
        for (i, row) in rows.enumerated() {
            let got = need(profile(password: row.password, kid: row.kid, family: row.family), .remember,
                           fromKid: row.fromKid, token: row.token, members: row.members)
            XCTAssertEqual(got, row.want, "row \(i)")
        }
    }

    /// «Помнить всех»: all 2^6 inputs against the spec's invariants.
    func testRememberInvariantsOverEveryInput() {
        for n in 0..<64 {
            let fromKid = n & 1 != 0, kid = n & 2 != 0, family = n & 4 != 0
            let password = n & 8 != 0, token = n & 16 != 0, members = n & 32 != 0
            let got = need(profile(password: password, kid: kid, family: family), .remember,
                           fromKid: fromKid, token: token, members: members)
            let label = "fromKid=\(fromKid) kid=\(kid) family=\(family) password=\(password) token=\(token) members=\(members)"
            if fromKid && !kid {
                XCTAssertNotEqual(got, .none, "a kid never slips into another kind of profile: \(label)")
            }
            if got == .confirm(password: false) {
                XCTAssertFalse(password, label)
                XCTAssertFalse(family && members, "a Family with password members offers a member's password: \(label)")
            }
            if !fromKid && token {
                XCTAssertEqual(got, .none, "a stored token opens without asking: \(label)")
            }
            if !fromKid && !token && !password {
                XCTAssertEqual(got, .none, "no password, no kid side: one press: \(label)")
            }
        }
    }

    /// «From»: the live session wins, then the stored flag; never recorded counts as a kid only
    /// when tokens are stored on this TV.
    func testFromKid() {
        let rows: [(session: Bool?, stored: Bool?, tokens: Bool, want: Bool)] = [
            (true, false, false, true),
            (false, true, true, false),
            (true, nil, false, true),
            (false, nil, true, false),
            (nil, true, false, true),
            (nil, false, true, false),
            (nil, nil, true, true),
            (nil, nil, false, false),
        ]
        for row in rows {
            XCTAssertEqual(ProfileGate.fromKid(sessionIsKid: row.session, storedLastKid: row.stored, hasStoredTokens: row.tokens), row.want,
                           "session=\(String(describing: row.session)) stored=\(String(describing: row.stored)) tokens=\(row.tokens)")
        }
    }

    /// Review Focus 1: a kid watched, signed out, the TV restarted; «Помнить всех»; Pavel's token is stored.
    func testKidSignedOutThenRestartStillGuardsAnAdult() {
        let suite = "gate-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let memory = TVProfileMemory(defaults: defaults)
        memory.setLastKid(true, serverId: "s-1")
        memory.forget(4, serverId: "s-1") // «Выйти» of the kid
        let from = ProfileGate.fromKid(sessionIsKid: nil, storedLastKid: memory.lastKid(serverId: "s-1"), hasStoredTokens: true)
        XCTAssertEqual(need(profile(password: true), .remember, fromKid: from, token: true), .confirm(password: true))
    }

    /// Review Focus 2: back in «Спрашивать», the next change of profile revokes the stored tokens of the
    /// profiles with a password, except the one coming in; passwordless ones stay. «Помнить всех» and an
    /// older core sweep nothing.
    func testSweepOnAsk() {
        let profiles = [
            Profile(id: 1, name: "Daria", avatar: "grad-1", hasPassword: true),
            Profile(id: 3, name: "Family", avatar: "grad-2", hasPassword: true, isFamily: true),
            Profile(id: 4, name: "Pavel", avatar: "grad-3", hasPassword: true),
            Profile(id: 5, name: "Konstantin", avatar: "grad-4", hasPassword: false),
        ]
        let remembered: Set<Int> = [1, 4, 5, 9]
        XCTAssertEqual(ProfileGate.sweptOnSwitch(mode: .ask, remembered: remembered, profiles: profiles, incoming: 1), [4])
        XCTAssertEqual(ProfileGate.sweptOnSwitch(mode: .ask, remembered: remembered, profiles: profiles, incoming: 5), [1, 4])
        XCTAssertEqual(ProfileGate.sweptOnSwitch(mode: .remember, remembered: remembered, profiles: profiles, incoming: 1), [])
        XCTAssertEqual(ProfileGate.sweptOnSwitch(mode: .legacy, remembered: remembered, profiles: profiles, incoming: 1), [])
    }
}
