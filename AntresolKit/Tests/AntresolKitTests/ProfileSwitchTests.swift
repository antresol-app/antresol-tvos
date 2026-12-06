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
        let expiredOk = await okClient.sessionExpired()
        XCTAssertFalse(expiredOk)
        XCTAssertEqual(ok.requests.map(\.pathAndQuery), ["/api/me"])
        XCTAssertEqual(ok.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer tok")

        let gone = MockTransport { _ in .json(#"{"error":"Sign in required"}"#, status: 401) }
        let expiredGone = await APIClient(baseURL: base, token: "tok", transport: gone).sessionExpired()
        XCTAssertTrue(expiredGone)

        let busy = MockTransport { _ in .json(#"{"error":"busy"}"#, status: 503) }
        let expiredBusy = await APIClient(baseURL: base, token: "tok", transport: busy).sessionExpired()
        XCTAssertFalse(expiredBusy)
    }

    /// The Top Shelf's shared session: published for a signed-in profile, kept while the app only decides who
    /// (starting up, or the picker over a live session), cleared when nobody is signed in and nobody is being asked.
    func testTheTopShelfKeepsTheLastShelfWhileWhoIsWatchingIsAsked() {
        let table: [(signedIn: Bool, launching: Bool, picker: Bool, action: TopShelfSessionAction)] = [
            (true, false, false, .publish),
            (true, true, false, .publish),
            (true, false, true, .publish),
            (false, true, false, .keep),        // restoring the saved session
            (false, false, true, .keep),        // «Who's watching?» over a live session
            (false, true, true, .keep),
            (false, false, false, .clear),      // signed out, 401, first run, server screen
        ]
        for row in table {
            XCTAssertEqual(
                TopShelfSessionAction.after(signedIn: row.signedIn, launching: row.launching, pickerOverSession: row.picker),
                row.action,
                "signedIn \(row.signedIn), launching \(row.launching), picker \(row.picker)"
            )
        }
    }
}
