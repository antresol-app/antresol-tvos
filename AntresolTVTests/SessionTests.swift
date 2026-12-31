import AntresolKit
import XCTest
@testable import AntresolTV

/// Session, sign-in and addons of the app against a stubbed network (`StubServers`): nothing leaves the simulator.
@MainActor
final class SessionTests: XCTestCase {
    private static let sid = "0123456789abcdef0123456789abcdef"
    /// What `StubServers.replaced()` names itself.
    private static let newSid = "ffffffffffffffffffffffffffffffff"
    private let tokens = MemoryTokens()
    private var appState: AppState!
    private var settings: AppSettings!

    override func setUp() async throws {
        URLProtocol.registerClass(StubServers.self)
        StubServers.reset()
        let suite = "app.antresol.tv.session-tests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        settings = AppSettings(defaults: defaults, keychain: Keychain(service: suite))
        settings.serverURL = nil
        appState = AppState(settings: settings, tokens: tokens, memory: TVProfileMemory(defaults: defaults))
    }

    override func tearDown() async throws {
        StubServers.releaseAll()
        URLProtocol.unregisterClass(StubServers.self)
    }

    // MARK: - App Transport Security

    /// With `NSAllowsLocalNetworking` beside it the system ignores `NSAllowsArbitraryLoads`: a server on
    /// plain http by a router's name, a public or a Tailscale address is then refused before it is asked.
    func testPlainHTTPIsAllowedForTheAppAndTheTopShelf() async throws {
        let extensionURL = try XCTUnwrap(Bundle.main.builtInPlugInsURL).appendingPathComponent("TopShelf.appex")
        let topShelf = try XCTUnwrap(Bundle(url: extensionURL), "the extension is embedded")
        for bundle in [Bundle.main, topShelf] {
            let ats = try XCTUnwrap(bundle.object(forInfoDictionaryKey: "NSAppTransportSecurity") as? [String: Any])
            XCTAssertEqual(ats["NSAllowsArbitraryLoads"] as? Bool, true, bundle.bundlePath)
            for key in ["NSAllowsLocalNetworking", "NSAllowsArbitraryLoadsForMedia", "NSAllowsArbitraryLoadsInWebContent"] {
                XCTAssertNil(ats[key], "\(key) switches NSAllowsArbitraryLoads off: \(bundle.bundlePath)")
            }
        }
        do {
            _ = try await URLSession.shared.data(from: URL(string: "http://nas.invalid:8420/api/health")!)
            XCTFail("the name does not exist")
        } catch let error as URLError {
            XCTAssertNotEqual(error.code, .appTransportSecurityRequiresSecureConnection)
        }
    }

    // MARK: - The server screen

    func testCancelOnTheServerScreenEndsTheConnectionBeingTried() async throws {
        try await appState.connect(to: "tv-a.lan")
        appState.changeServer()
        StubServers.hold("tv-b.lan")
        let app = appState!
        let other = Task { try await app.connect(to: "tv-b.lan") }
        try await wait("the request") { StubServers.requests.contains { $0.url?.host == "tv-b.lan" } }

        appState.cancelServerChange()
        StubServers.releaseAll()
        let result = await other.result

        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        XCTAssertEqual(appState.server?.url.host, "tv-a.lan")
        XCTAssertEqual(settings.serverURL?.host, "tv-a.lan")
        XCTAssertEqual(appState.phase, .needsProfile)
    }

    // MARK: - Phone setup

    func testPhoneSetupAsksARemoteHostOverHTTPSAndNotOverHTTP() async throws {
        StubServers.answer { request in
            request.url?.scheme == "https" ? (500, "{}") : nil
        }
        do {
            _ = try await appState.setUpFromPhone(server: "media.example.com", serverId: nil, allowUnencrypted: false)
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? TVSetupFailure, .unencrypted)
        }
        XCTAssertEqual(StubServers.requests.compactMap { $0.url?.absoluteString }, ["https://media.example.com/api/health"])
        XCTAssertNil(appState.server)
    }

    // MARK: - A stranger at the server's address

    func testAStrangers401AtTheServersAddressKeepsTheTokens() async throws {
        let profile = try JSONDecoder().decode(Profile.self, from: Data(#"{"id":5,"name":"Anna","avatar":"grad-1"}"#.utf8))
        let key = CredentialKey(serverId: Self.sid, userId: 5)
        try await appState.connect(to: "tv-a.lan")
        try tokens.setToken("tok", for: key)

        // another device took the address: it is not the server, it is sent no token, and its 401 is no
        // answer of the server's
        StubServers.stranger()
        do {
            _ = try await appState.selectProfile(profile)
            XCTFail("signed in at a stranger")
        } catch {}
        XCTAssertEqual(tokens.token(for: key), "tok")
        XCTAssertEqual(StubServers.tokensSent, [])

        StubServers.reset()
        let picked = try await appState.selectProfile(profile)
        XCTAssertEqual(picked, .signedIn)

        StubServers.stranger()
        appState.handleUnauthorized()
        try await wait("the check of the 401") { StubServers.requests.contains { $0.url?.path == "/api/health" } }
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(tokens.token(for: key), "tok")
        XCTAssertEqual(appState.currentUser?.id, 5)
    }

    // MARK: - Another server at the address

    /// The server was reinstalled while the app stayed resident: the app moves to the new one, as a relaunch would.
    func testAServerWithANewIdIsJoinedAnewAndTheOldTokenStays() async throws {
        let profile = try anna()
        let key = CredentialKey(serverId: Self.sid, userId: 5)
        try await appState.connect(to: "tv-a.lan")
        try tokens.setToken("tok", for: key)
        _ = try await appState.selectProfile(profile)

        StubServers.replaced()
        appState.handleUnauthorized()
        try await wait("the new server") { appState.server?.serverId == Self.newSid }

        XCTAssertEqual(appState.phase, .needsProfile)
        XCTAssertNil(appState.shellUser)
        XCTAssertNil(settings.lastUserId)
        XCTAssertEqual(tokens.token(for: key), "tok")
    }

    /// «Кто смотрит?» lists the new server's profiles: the old server's token is not tried on one of them.
    func testAProfileOfAReplacedServerIsNotSentTheOldToken() async throws {
        let profile = try anna()
        let key = CredentialKey(serverId: Self.sid, userId: 5)
        try await appState.connect(to: "tv-a.lan")
        try tokens.setToken("tok", for: key)
        StubServers.replaced()

        do {
            _ = try await appState.selectProfile(profile)
            XCTFail("signed in with the old server's token")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }

        XCTAssertEqual(StubServers.tokensSent, [])
        XCTAssertEqual(appState.server?.serverId, Self.newSid)
        XCTAssertEqual(tokens.token(for: key), "tok")
        // the answer that told of the new server is the one it is joined on
        XCTAssertEqual(StubServers.requests.filter { $0.url?.path == "/api/health" }.count, 1)
    }

    /// The answer about a replaced server comes after the viewer joined it at another address: that address stays.
    func testACheckAnsweredAfterTheAddressWasChangedMovesNothingBack() async throws {
        let profile = try anna()
        try await appState.connect(to: "tv-a.lan")
        StubServers.answer { request in
            request.url?.host == "tv-a.lan" && request.url?.path == "/api/health"
                ? (200, #"{"ok":true,"serverId":"ffffffffffffffffffffffffffffffff","version":"1"}"#) : nil
        }
        StubServers.hold("tv-a.lan")
        let asked = StubServers.requests.count
        let pick = Task { try await appState.selectProfile(profile) }
        try await wait("the check") { StubServers.requests.count > asked }
        try await appState.connect(to: "tv-b.lan")
        StubServers.releaseAll()
        _ = await pick.result

        XCTAssertEqual(appState.server?.url.host, "tv-b.lan")
        XCTAssertEqual(appState.server?.serverId, Self.sid)
        XCTAssertEqual(settings.serverURL?.host, "tv-b.lan")
    }

    /// The server is replaced while the sign-in code is up: the token a phone approves is the new server's.
    func testACodeApprovedByANewServerIsKeptUnderItsId() async throws {
        try await appState.connect(to: "tv-a.lan")
        let session = try XCTUnwrap(appState.makePairingSession())
        StubServers.replaced()

        _ = try await appState.runPairing(session) { _ in }

        XCTAssertEqual(tokens.token(for: CredentialKey(serverId: Self.newSid, userId: 5)), "paired")
        XCTAssertNil(tokens.token(for: CredentialKey(serverId: Self.sid, userId: 5)))
        XCTAssertEqual(appState.currentUser?.id, 5)
    }

    // MARK: - The Top Shelf

    /// A session an older version shared has no server id, which the extension asks for over plain http: it is
    /// written again at launch, with the picker open over the profile too.
    func testTheSharedSessionGetsTheServersIdBehindTheLaunchPicker() async throws {
        settings.serverURL = URL(string: "http://tv-a.lan:8420")
        settings.lastUserId = 5
        settings.askProfileAtLaunch = true
        try tokens.setToken("tok", for: CredentialKey(serverId: Self.sid, userId: 5))
        SharedSessionStore.clear()
        SharedSessionStore.save(SharedSession(serverURL: try XCTUnwrap(settings.serverURL), userId: 5, language: "en"), token: "tok")
        defer { SharedSessionStore.clear() }
        XCTAssertNotNil(SharedSessionStore.load(), "the test host has the shared group")
        let memory = TVProfileMemory(defaults: try XCTUnwrap(UserDefaults(suiteName: "app.antresol.tv.session-tests")))
        let app = AppState(settings: settings, tokens: tokens, memory: memory)

        await app.bootstrap()

        XCTAssertEqual(app.phase, .needsProfile)
        XCTAssertEqual(SharedSessionStore.load()?.session.serverId, Self.sid)
    }

    // MARK: - Addons

    func testAnAddonThatStartsLaterIsOfferedWhenTheServerSaysSo() async throws {
        try await appState.connect(to: "tv-a.lan")
        try tokens.setToken("tok", for: CredentialKey(serverId: Self.sid, userId: 5))
        let profile = try JSONDecoder().decode(Profile.self, from: Data(#"{"id":5,"name":"Anna","avatar":"grad-1"}"#.utf8))
        _ = try await appState.selectProfile(profile)
        StubServers.answer { $0.url?.path == "/api/addons/web" ? (200, "[]") : nil }
        let addons = AddonWays()
        await addons.load(using: appState)
        XCTAssertTrue(addons.snapshot.isEmpty)

        StubServers.answer { request in
            switch request.url?.path {
            case "/api/addons/web": return (200, #"[{"id":"alpha","entry":"/a"}]"#)
            case "/api/addons/alpha/x/app":
                return (200, #"{"v":1,"ways":[{"id":"a1","label":"A1","role":"watch","kinds":["movie"]}]}"#)
            default: return nil
            }
        }
        appState.handle(ServerEvent(type: ServerEvent.addonsChanged, data: Data()))
        try await wait("the way") { addons.snapshot.ways.map(\.id) == ["alpha/a1"] }
    }

    // MARK: - Paged grids

    /// The cards on screen ask once; a next page that failed is asked for again without them.
    func testAFailedNextPageIsAskedForAgainWhileItsCardIsOnScreen() async throws {
        try await appState.connect(to: "tv-a.lan")
        let films = (1...4).map { #"{"id":\#($0),"kind":"movie","title":"Film \#($0)"}"# }
        let cards = try JSONDecoder().decode([Card].self, from: Data("[\(films.joined(separator: ","))]".utf8))
        var calls = 0
        var down = 1
        let list = PagedList<Card>(pageSize: 2, key: \.uniqueKey)
        let fetch: PagedList<Card>.Fetch = { _, offset, _ in
            if offset > 0 {
                calls += 1
                if calls <= down { throw APIError.transport("restarting") }
            }
            return Page(items: Array(cards[offset..<offset + 2]), total: 4)
        }
        await list.reload(using: appState, key: 1, fetch)
        let card = Task { await list.loadMoreIfNeeded(after: cards[1], using: appState) }
        try await wait("the second page") { list.items.count == 4 }
        XCTAssertEqual(calls, 2)
        card.cancel()

        // the card leaves the screen: nothing is asked after it
        calls = 0
        down = .max
        await list.reload(using: appState, key: 2, fetch)
        let gone = Task { await list.loadMoreIfNeeded(after: cards[1], using: appState) }
        try await wait("the first try") { calls == 1 }
        gone.cancel()
        await gone.value
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(calls, 1)
    }

    private func anna() throws -> Profile {
        try JSONDecoder().decode(Profile.self, from: Data(#"{"id":5,"name":"Anna","avatar":"grad-1"}"#.utf8))
    }

    private func wait(_ what: String, _ done: () -> Bool) async throws {
        for _ in 0..<200 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("timed out: \(what)")
    }
}

private final class MemoryTokens: TokenStore, @unchecked Sendable {
    private let tokens = Locked<[String: String]>([:])

    func token(for key: CredentialKey) -> String? { tokens.withLock { $0[key.account] } }
    func setToken(_ token: String, for key: CredentialKey) throws { tokens.withLock { $0[key.account] = token } }
    func removeToken(for key: CredentialKey) throws { tokens.withLock { $0[key.account] = nil } }
}

/// Every request of `URLSession.shared` to the stubbed hosts, answered here.
private final class StubServers: URLProtocol, @unchecked Sendable {
    typealias Answer = @Sendable (URLRequest) -> (Int, String)?

    private struct State {
        var answer: Answer?
        var requests: [URLRequest] = []
        var held: Set<String> = []
        var waiting: [StubServers] = []
    }

    private static let state = Locked(State())
    private static let hosts: Set<String> = ["tv-a.lan", "tv-b.lan", "media.example.com"]

    static var requests: [URLRequest] { state.withLock { $0.requests } }

    /// What answers before the defaults (a healthy server with one profile, `id` 5).
    static func answer(_ answer: @escaping Answer) { state.withLock { $0.answer = answer } }

    /// The `Authorization` of every request since the last reset (or change of who answers).
    static var tokensSent: [String] { requests.compactMap { $0.value(forHTTPHeaderField: "Authorization") } }

    /// Another device at the address: no Antresol server, and it refuses whatever it is sent.
    static func stranger() {
        state.withLock { $0.requests = [] }
        answer { _ in (401, #"{"error":"no"}"#) }
    }

    /// The server at the address is another one now: it names a new id, refuses the old tokens and approves a
    /// sign-in code at once.
    static func replaced() {
        state.withLock { $0.requests = [] }
        answer { request in
            switch request.url?.path {
            case "/api/health": return (200, #"{"ok":true,"serverId":"ffffffffffffffffffffffffffffffff","version":"1"}"#)
            case "/api/auth/pair/start":
                return (200, #"{"code":"ABC234","secret":"s","url":"http://tv-a.lan:8420/pair","expiresAt":"2099-01-01T00:00:00Z","interval":1}"#)
            case "/api/auth/pair/poll":
                return (200, #"{"status":"approved","token":"paired","user":{"id":5,"name":"Anna","avatar":"grad-1"}}"#)
            case "/api/me":
                return request.value(forHTTPHeaderField: "Authorization") == "Bearer paired"
                    ? (200, #"{"id":5,"name":"Anna","avatar":"grad-1"}"#) : (401, #"{"error":"no"}"#)
            default: return (404, #"{"error":"not found"}"#)
            }
        }
    }

    static func hold(_ host: String) { state.withLock { _ = $0.held.insert(host) } }

    static func releaseAll() {
        let waiting = state.withLock { state -> [StubServers] in
            defer { state.waiting = [] }
            state.held = []
            return state.waiting
        }
        waiting.forEach { $0.respond() }
    }

    static func reset() {
        releaseAll()
        state.withLock { $0 = State() }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        hosts.contains(request.url?.host ?? "")
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private let stopped = Locked(false)

    override func startLoading() {
        let held = Self.state.withLock { state -> Bool in
            state.requests.append(request)
            guard state.held.contains(request.url?.host ?? "") else { return false }
            state.waiting.append(self)
            return true
        }
        if !held { respond() }
    }

    override func stopLoading() {
        stopped.withLock { $0 = true }
    }

    private func respond() {
        guard !stopped.withLock({ $0 }), let url = request.url else { return }
        let answer = Self.state.withLock { $0.answer }
        let (status, body) = answer?(request) ?? Self.usual(url.path)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func usual(_ path: String) -> (Int, String) {
        switch path {
        case "/api/health": return (200, #"{"ok":true,"serverId":"0123456789abcdef0123456789abcdef","version":"1"}"#)
        case "/api/me": return (200, #"{"id":5,"name":"Anna","avatar":"grad-1"}"#)
        default: return (404, #"{"error":"not found"}"#)
        }
    }
}
