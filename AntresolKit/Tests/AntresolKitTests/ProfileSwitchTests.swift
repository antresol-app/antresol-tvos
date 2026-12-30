import XCTest
@testable import AntresolKit

final class ProfileSwitchTests: XCTestCase {
    private let base = URL(string: "http://tv.test:8420")!

    func testPickingTheCurrentProfileReturnsWithoutPassword() {
        let admin = User(id: 1, name: "Admin", avatar: "grad-1", hasPassword: true)
        let change = ProfileSwitch(from: admin)
        XCTAssertTrue(change.returnsToCurrent(picking: 1))
        XCTAssertFalse(change.returnsToCurrent(picking: 2))
    }

    func testOnlyAPasswordProfileTokenIsRevokedAfterAnotherSignsIn() {
        let admin = ProfileSwitch(from: User(id: 1, name: "Admin", avatar: "grad-1", hasPassword: true))
        XCTAssertTrue(admin.revokesLeftToken(signedInAs: 2))
        XCTAssertFalse(admin.revokesLeftToken(signedInAs: 1))
        let kid = ProfileSwitch(from: User(id: 2, name: "Kid", avatar: "grad-2", hasPassword: false))
        XCTAssertFalse(kid.revokesLeftToken(signedInAs: 1))
    }

    /// The avatar opens «Кто смотрит?» over a password profile; a password that is never entered (Cancel) signs
    /// nobody in. The profile's own tile and its sign-in are the only ways out that keep it: no password asked,
    /// no token revoked.
    func testAnAbandonedSwitchFromAPasswordProfileKeepsItsSession() {
        let anna = ProfileSwitch(from: User(id: 1, name: "Anna", avatar: "grad-1", hasPassword: true))
        XCTAssertTrue(anna.returnsToCurrent(picking: 1))
        XCTAssertFalse(anna.revokesLeftToken(signedInAs: 1))
        // another profile picked and its password cancelled: still no sign-in, so nothing to revoke
        XCTAssertFalse(anna.returnsToCurrent(picking: 2))
    }

    func testA401ElsewhereIsAnExpiredSessionOnlyWhenMeSays401() async {
        let ok = MockTransport { _ in .json(#"{"id":1,"name":"Admin","avatar":"grad-1"}"#) }
        let okClient = APIClient(baseURL: base, token: "tok", transport: ok)
        let checkedOk = await okClient.checkSession(serverId: sid)
        XCTAssertEqual(checkedOk, .kept)
        XCTAssertEqual(ok.requests.map(\.pathAndQuery), ["/api/me"])
        XCTAssertEqual(ok.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer tok")

        let gone = refusing(health: sid)
        let checkedGone = await APIClient(baseURL: base, token: "tok", transport: gone).checkSession(serverId: sid)
        XCTAssertEqual(checkedGone, .expired)
        XCTAssertNil(gone.requests.last?.value(forHTTPHeaderField: "Authorization"), "the server is asked who it is without the token")

        let busy = MockTransport { _ in .json(#"{"error":"busy"}"#, status: 503) }
        let checkedBusy = await APIClient(baseURL: base, token: "tok", transport: busy).checkSession(serverId: sid)
        XCTAssertEqual(checkedBusy, .kept)
    }

    private let sid = "0123456789abcdef0123456789abcdef"

    /// `/api/me` refuses; `/api/health` names `health`.
    private func refusing(health: String) -> MockTransport {
        MockTransport { request in
            request.url?.path == "/api/health"
                ? .json(#"{"ok":true,"serverId":"\#(health)","version":"1"}"#)
                : .json(#"{"error":"Sign in required"}"#, status: 401)
        }
    }

    /// A new DHCP address: what answers there is no server of ours, and its 401 signs nobody out. Another Antresol
    /// server there is told apart: the app has to move to it.
    func testAStrangers401KeepsTheSession() async {
        let stranger = MockTransport { _ in .json("Unauthorized", status: 401) }
        let checked = await APIClient(baseURL: base, token: "tok", transport: stranger).checkSession(serverId: sid)
        XCTAssertEqual(checked, .kept)
        let other = refusing(health: "ffffffffffffffffffffffffffffffff")
        let checkedOther = await APIClient(baseURL: base, token: "tok", transport: other).checkSession(serverId: sid)
        XCTAssertEqual(checkedOther, .anotherServer)
    }

    /// Before the Top Shelf sends its token over plain http the address must name the server.
    func testOnlyTheSameServerOverHTTPMayBeSentTheToken() async {
        let same = MockTransport { _ in .json(#"{"ok":true,"serverId":"\#(self.sid.uppercased())","version":"1"}"#) }
        let client = APIClient(baseURL: base, token: "tok", transport: same)
        let ok = await client.isServer(sid)
        XCTAssertTrue(ok)
        XCTAssertEqual(same.requests.map(\.pathAndQuery), ["/api/health"])
        XCTAssertNil(same.requests.first?.value(forHTTPHeaderField: "Authorization"))
        let other = await client.isServer("ffffffffffffffffffffffffffffffff")
        XCTAssertFalse(other)
        for unknown in [nil, ""] {
            let answer = await client.isServer(unknown)
            XCTAssertFalse(answer, "a session without a server id is not trusted over http")
        }

        // https proves itself by its certificate: nothing is asked
        let silent = MockTransport { _ in .json("x", status: 500) }
        let secure = APIClient(baseURL: URL(string: "https://media.example.com")!, token: "tok", transport: silent)
        let trusted = await secure.isServer(sid)
        XCTAssertTrue(trusted)
        XCTAssertTrue(silent.requests.isEmpty)
    }

    /// The Top Shelf's shared session: published for a signed-in profile, kept while the app only decides who
    /// (starting up, or the picker over a live session), cleared when nobody is signed in and nobody is being asked.
    /// A server that is away or being changed signs nobody out.
    func testTheTopShelfKeepsTheLastShelfWhileWhoIsWatchingIsAsked() {
        let table: [(signedIn: Bool, launching: Bool, picker: Bool, action: TopShelfSessionAction)] = [
            (true, false, false, .publish),
            (true, true, false, .publish),
            (true, false, true, .publish),
            (false, true, false, .keep),        // restoring the saved session
            (false, false, true, .keep),        // «Who's watching?» over a live session
            (false, true, true, .keep),
            (false, false, false, .clear),      // signed out, 401, first run, another server
        ]
        for row in table {
            XCTAssertEqual(
                TopShelfSessionAction.after(signedIn: row.signedIn, launching: row.launching, pickerOverSession: row.picker),
                row.action,
                "signedIn \(row.signedIn), launching \(row.launching), picker \(row.picker)"
            )
        }
        XCTAssertEqual(TopShelfSessionAction.after(signedIn: false, launching: false, pickerOverSession: false, serverUnreachable: true),
                       .keep, "the server reboots while the TV starts")
        XCTAssertEqual(TopShelfSessionAction.after(signedIn: false, launching: false, pickerOverSession: false, changingServer: true),
                       .keep, "«Change Server» keeps the session until another connects")
    }
}
