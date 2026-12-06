import Foundation
import XCTest
@testable import AntresolKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// «Продолжить на TV» on the TV: the client of `/api/sendto`, and the coordinator behind the banner.
@MainActor
final class OfferCoordinatorTests: XCTestCase {
    private let base = URL(string: "http://tv.test:8420")!
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func offerJSON(id: Int = 5, expires: String = "2027-01-15T08:30:00.000Z", body: String = #""item":{"id":7}"#) -> String {
        """
        {"offer":{"id":\(id),"from":{"id":2,"name":"Anna","avatar":"grad-3","photo":""},"title":"Arrival","subtitle":"2016",
        "poster":"/api/images/poster/abc.jpg",\(body),"positionMs":43000,"expiresAt":"\(expires)"}}
        """
    }

    private func offer(id: Int = 5, expiresIn seconds: TimeInterval = 1800, item: Int? = 7, online: OfferOnline? = nil) -> Offer {
        Offer(id: id, from: OfferSender(id: 2, name: "Anna", avatar: "grad-3"), title: "Arrival", subtitle: "2016",
              item: online == nil ? item.map(OfferItem.init(id:)) : nil, online: online, positionMs: 43000,
              expiresAt: start.addingTimeInterval(seconds))
    }

    // MARK: - The client

    func testPendingReadsTheOfferAndNoContentIsNone() async throws {
        var status = 200
        let transport = MockTransport { _ in status == 200 ? .json(self.offerJSON()) : MockTransport.Reply(status: status, body: Data(), headers: [:]) }
        let api = APIClient(baseURL: base, token: "t", transport: transport)
        let answer = try await api.pendingOffer()
        let offer = try XCTUnwrap(answer)
        XCTAssertEqual(offer.id, 5)
        XCTAssertEqual(offer.from.name, "Anna")
        XCTAssertEqual(offer.item, OfferItem(id: 7))
        XCTAssertNil(offer.online)
        XCTAssertEqual(offer.startSec, 43)
        XCTAssertEqual(offer.expiresAt, Timestamp.parse("2027-01-15T08:30:00Z"))
        XCTAssertEqual(transport.requests.last?.httpMethod, "GET")
        XCTAssertEqual(transport.requests.last?.pathAndQuery, "/api/sendto/pending")
        XCTAssertEqual(transport.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer t")
        for none in [204, 404, 405] {
            status = none
            let answer = try await api.pendingOffer()
            XCTAssertNil(answer, "\(none)")
        }
        status = 500
        do {
            _ = try await api.pendingOffer()
            XCTFail("a failing server is no 'no offer'")
        } catch let error as APIError {
            XCTAssertEqual(error.statusCode, 500)
        }
    }

    func testAnOnlineOfferKeepsItsWayAndRef() async throws {
        let body = #""online":{"addon":"alpha","way":"go","kind":"series","tmdbId":42,"season":1,"episode":2,"ref":"p.r1","title":"Arrival","poster":""}"#
        let transport = MockTransport { _ in .json(self.offerJSON(body: body)) }
        let answer = try await APIClient(baseURL: base, token: "t", transport: transport).pendingOffer()
        let offer = try XCTUnwrap(answer)
        XCTAssertNil(offer.item)
        XCTAssertEqual(offer.online, OfferOnline(addon: "alpha", way: "go", kind: "series", tmdbId: 42, season: 1, episode: 2, ref: "p.r1"))
        // A movie's season and episode come as 0: no season.
        let movie = try JSONDecoder().decode(OfferOnline.self, from: Data(#"{"addon":"alpha","way":"go","kind":"movie","tmdbId":9,"season":0,"episode":0,"ref":"p"}"#.utf8))
        XCTAssertNil(movie.season)
        XCTAssertNil(movie.episode)
        XCTAssertNil(movie.target.season)
    }

    func testAcceptAndDeclineCallTheirRoutes() async throws {
        let transport = MockTransport { request in
            request.url!.path.hasSuffix("/accept") ? .json(#"{"item":{"id":7},"positionMs":43000}"#) : .noContent
        }
        let api = APIClient(baseURL: base, token: "t", transport: transport)
        let accepted = try await api.acceptOffer(id: 5)
        XCTAssertEqual(accepted, AcceptedOffer(item: OfferItem(id: 7), positionMs: 43000))
        try await api.declineOffer(id: 5)
        XCTAssertEqual(transport.requests.map { "\($0.httpMethod!) \($0.pathAndQuery)" },
                       ["POST /api/sendto/5/accept", "POST /api/sendto/5/decline"])
    }

    // MARK: - The coordinator

    /// Review Focus 2: asked at launch and again by the event of the same send, the offer is shown once;
    /// once answered, a later check does not bring it back. Only one request runs at a time.
    func testLaunchThenEventShowsOnce() async {
        let service = FakeOffers()
        service.pending = offer()
        let coordinator = OfferCoordinator(service: service, clock: .fixed(start))
        var shown: [Int?] = []
        coordinator.onChange = { shown.append($0?.id) }

        // The launch's check is still waiting for the server when the event arrives.
        service.hold = true
        let launch = Task { await coordinator.check(.launch) }
        await service.waitForRequests(1)
        coordinator.onEvent(ServerEvent(type: ServerEvent.sendtoOffered, data: Data(#"{"deviceKey":"tv-key-1","id":5}"#.utf8)))
        await Task.yield()
        XCTAssertEqual(service.pendingCalls, 1, "the event's check waits for the one running")
        service.release()
        await launch.value
        await coordinator.check(.event) // the event's own check, once more
        XCTAssertEqual(coordinator.current?.id, 5)
        XCTAssertEqual(shown, [5])
        XCTAssertEqual(service.maxConcurrent, 1)

        await coordinator.notNow()
        XCTAssertNil(coordinator.current)
        XCTAssertEqual(service.declined, [5])
        // The server still answers it (the decline raced the check): it is not shown again.
        await coordinator.check(.resume)
        XCTAssertNil(coordinator.current)
        XCTAssertEqual(shown, [5, nil])

        // A new send is a new offer.
        service.pending = offer(id: 6)
        await coordinator.check(.event)
        XCTAssertEqual(coordinator.current?.id, 6)
    }

    func testClearedHides() async {
        let service = FakeOffers()
        service.pending = offer()
        let coordinator = OfferCoordinator(service: service, clock: .fixed(start))
        await coordinator.check(.launch)
        coordinator.onEvent(ServerEvent(type: ServerEvent.sendtoCleared, data: Data(#"{"deviceKey":"tv-key-1","id":4}"#.utf8)))
        XCTAssertEqual(coordinator.current?.id, 5, "another offer's clear changes nothing")
        coordinator.onEvent(ServerEvent(type: ServerEvent.sendtoCleared, data: Data(#"{"deviceKey":"tv-key-1","id":5}"#.utf8)))
        XCTAssertNil(coordinator.current)
        await coordinator.check(.resume)
        XCTAssertNil(coordinator.current, "a cleared offer is not shown again")
        // The server has none any more: an offer still on screen goes.
        service.pending = offer(id: 8)
        await coordinator.check(.event)
        XCTAssertEqual(coordinator.current?.id, 8)
        service.pending = nil
        await coordinator.check(.resume)
        XCTAssertNil(coordinator.current)
    }

    func testWatchItemStartsAtPosition() async {
        let service = FakeOffers()
        service.pending = offer()
        service.accepted = .success(AcceptedOffer(item: OfferItem(id: 7), positionMs: 43000))
        let coordinator = OfferCoordinator(service: service, clock: .fixed(start))
        let player = FakePlayer()
        await coordinator.check(.launch)
        let accepted = await coordinator.watch(player: player)
        XCTAssertEqual(accepted?.item?.id, 7)
        XCTAssertEqual(service.acceptedIds, [5])
        XCTAssertEqual(player.items.count, 1)
        XCTAssertEqual(player.items.first?.id, 7)
        XCTAssertEqual(player.items.first?.startSec, 43.0)
        XCTAssertTrue(player.runs.isEmpty)
        XCTAssertNil(coordinator.current)
        XCTAssertFalse(coordinator.isAnswering)
    }

    func testWatchOnlineRunsWithRefAndStartSec() async throws {
        let online = OfferOnline(addon: "alpha", way: "go", kind: "series", tmdbId: 42, season: 1, episode: 2, ref: "p.r1")
        let service = FakeOffers()
        service.pending = offer(online: online)
        service.accepted = .success(AcceptedOffer(online: online, positionMs: 61500))
        let coordinator = OfferCoordinator(service: service, clock: .fixed(start))
        let player = FakePlayer()
        await coordinator.check(.launch)
        await coordinator.watch(player: player)
        XCTAssertTrue(player.items.isEmpty)
        let run = try XCTUnwrap(player.runs.first)
        XCTAssertEqual(run.addon, "alpha")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(run.request)) as? [String: Any])
        XCTAssertEqual(body["way"] as? String, "go")
        XCTAssertEqual(body["kind"] as? String, "series")
        XCTAssertEqual(body["tmdbId"] as? Int, 42)
        XCTAssertEqual(body["season"] as? Int, 1)
        XCTAssertEqual(body["episode"] as? Int, 2)
        XCTAssertEqual(body["ref"] as? String, "p.r1")
        XCTAssertEqual(body["startSec"] as? Double, 61.5)
        XCTAssertNil(body["quick"], "the ref plays as it is: no chooser")
    }

    /// Review Focus 3: the TV's profile became a kid's: «Watch» is refused, the banner closes with the
    /// server's words and nothing plays.
    /// Minor 2 of the review: a server fault (502 from the addon, 503 from the title service) leaves the
    /// offer to be pressed again; once the server is back it plays.
    func testServerFaultKeepsTheBannerToTryAgain() async {
        let service = FakeOffers()
        service.pending = offer()
        service.accepted = .failure(APIError.server(status: 502, message: "Расширение не ответило", code: nil, retryAfter: nil))
        let coordinator = OfferCoordinator(service: service, clock: .fixed(start))
        var failures = 0
        coordinator.onFailure = { _ in failures += 1 }
        let player = FakePlayer()
        await coordinator.check(.launch)
        await coordinator.watch(player: player)
        XCTAssertEqual(coordinator.current?.id, 5, "a 502 closed the offer for good")
        service.accepted = .failure(APIError.server(status: 503, message: nil, code: nil, retryAfter: nil))
        await coordinator.watch(player: player)
        XCTAssertEqual(coordinator.current?.id, 5)
        XCTAssertEqual(failures, 2)
        service.accepted = .success(AcceptedOffer(item: OfferItem(id: 7), positionMs: 43000))
        await coordinator.watch(player: player)
        XCTAssertEqual(player.items.first?.id, 7)
        XCTAssertNil(coordinator.current)
    }

    /// Minor 3: «Not now» pressed while «Watch» waits for its answer never declines.
    func testNotNowWhileWatchingDoesNothing() async {
        let service = FakeOffers()
        service.pending = offer()
        service.accepted = .success(AcceptedOffer(item: OfferItem(id: 7), positionMs: 43000))
        service.holdAccept = true
        let coordinator = OfferCoordinator(service: service, clock: .fixed(start))
        let player = FakePlayer()
        await coordinator.check(.launch)
        let watching = Task { await coordinator.watch(player: player) }
        for _ in 0..<500 where !coordinator.isAnswering {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertTrue(coordinator.isAnswering)
        await coordinator.notNow()
        XCTAssertTrue(service.declined.isEmpty, "«Not now» declined while «Watch» waited")
        XCTAssertEqual(coordinator.current?.id, 5)
        service.holdAccept = false
        _ = await watching.value
        XCTAssertEqual(player.items.first?.id, 7)
    }

    func testForbiddenClosesWithServerText() async throws {
        let text = "На «Гостиная» нельзя: детскому профилю недоступно"
        let transport = MockTransport { request in
            request.url!.path.hasSuffix("/accept")
                ? .json(#"{"error":"\#(text)"}"#, status: 403)
                : .json(self.offerJSON(expires: Timestamp.format(self.start.addingTimeInterval(1800))))
        }
        let coordinator = OfferCoordinator(service: APIClient(baseURL: base, token: "t", transport: transport), clock: .fixed(start))
        var failures: [String] = []
        coordinator.onFailure = { error in
            if case .server(_, let message, _, _)? = error as? APIError { failures.append(message ?? "") }
        }
        let player = FakePlayer()
        await coordinator.check(.launch)
        XCTAssertEqual(coordinator.current?.id, 5)
        let accepted = await coordinator.watch(player: player)
        XCTAssertNil(accepted)
        XCTAssertNil(coordinator.current)
        XCTAssertEqual(failures, [text])
        XCTAssertTrue(player.items.isEmpty && player.runs.isEmpty)
        // An addon's refusal (409) is the same.
        let service = FakeOffers()
        service.pending = offer(id: 9)
        service.accepted = .failure(APIError.server(status: 409, message: "Нет такого места", code: nil, retryAfter: nil))
        let other = OfferCoordinator(service: service, clock: .fixed(start))
        await other.check(.launch)
        await other.watch(player: player)
        XCTAssertNil(other.current)
        XCTAssertTrue(player.items.isEmpty && player.runs.isEmpty)
    }

    func testAnUnreachableServerKeepsTheBanner() async {
        let service = FakeOffers()
        service.pending = offer()
        service.accepted = .failure(APIError.transport("offline", hostUnreachable: true))
        let coordinator = OfferCoordinator(service: service, clock: .fixed(start))
        var failed = 0
        coordinator.onFailure = { _ in failed += 1 }
        await coordinator.check(.launch)
        await coordinator.watch(player: FakePlayer())
        XCTAssertEqual(coordinator.current?.id, 5)
        XCTAssertEqual(failed, 1)
    }

    func testNoBannerWhilePickingProfile() async {
        let service = FakeOffers()
        service.pending = offer()
        let coordinator = OfferCoordinator(service: service, clock: .fixed(start))
        coordinator.isPickingProfile = true
        await coordinator.check(.launch)
        coordinator.onEvent(ServerEvent(type: ServerEvent.sendtoOffered, data: Data(#"{"deviceKey":"tv-key-1","id":5}"#.utf8)))
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(service.pendingCalls, 0, "nothing is asked on «Кто смотрит?»")
        XCTAssertNil(coordinator.current)
        coordinator.isPickingProfile = false
        await coordinator.check(.profileChosen)
        XCTAssertEqual(service.pendingCalls, 1)
        XCTAssertEqual(coordinator.current?.id, 5)
        // The picker opened over it: it goes, and comes back after the pick (it was not answered).
        coordinator.isPickingProfile = true
        XCTAssertNil(coordinator.current)
        coordinator.isPickingProfile = false
        await coordinator.check(.profileChosen)
        XCTAssertEqual(coordinator.current?.id, 5)
    }

    func testAnAnswerForTheLastProfileIsDropped() async {
        let service = FakeOffers()
        service.pending = offer()
        service.hold = true
        let coordinator = OfferCoordinator(service: service, clock: .fixed(start))
        let check = Task { await coordinator.check(.launch) }
        await service.waitForRequests(1)
        coordinator.setService(nil) // signed out meanwhile
        service.release()
        await check.value
        XCTAssertNil(coordinator.current)
    }

    func testHidesAtExpiresAt() async {
        let clock = VirtualClock(start)
        let service = FakeOffers()
        service.pending = offer(expiresIn: 600)
        let coordinator = OfferCoordinator(service: service, clock: clock.offerClock)
        await coordinator.check(.launch)
        XCTAssertEqual(coordinator.current?.id, 5)
        await clock.waitForSleepers(1)
        clock.advance(by: 599)
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(coordinator.current?.id, 5)
        clock.advance(by: 1)
        await waitUntil { coordinator.current == nil }
        XCTAssertNil(coordinator.current)
        XCTAssertEqual(service.pendingCalls, 1, "hidden by its own timer, not by asking")
        // An offer that is already past its time is never shown.
        service.pending = offer(id: 6, expiresIn: 300)
        await coordinator.check(.event)
        XCTAssertNil(coordinator.current)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            await Task.yield()
        }
    }
}

// MARK: - Fakes

@MainActor
private final class FakePlayer: OfferPlayer {
    var items: [(id: Int, startSec: Double)] = []
    var runs: [(addon: String, request: WayRunRequest)] = []

    func playItem(id: Int, startSec: Double, offer: Offer) async {
        items.append((id, startSec))
    }

    func runOnline(addon: String, request: WayRunRequest, offer: Offer) async {
        runs.append((addon, request))
    }
}

private final class FakeOffers: OfferService, @unchecked Sendable {
    private struct State {
        var pending: Offer?
        var accepted: Result<AcceptedOffer, Error> = .failure(APIError.server(status: 404, message: nil, code: nil, retryAfter: nil))
        var hold = false
        var waiting: [CheckedContinuation<Void, Never>] = []
        var pendingCalls = 0
        var inFlight = 0
        var maxConcurrent = 0
        var acceptedIds: [Int] = []
        var declined: [Int] = []
        var holdAccept = false
    }

    private let state = Locked(State())

    var pending: Offer? {
        get { state.current.pending }
        set { state.withLock { $0.pending = newValue } }
    }
    var accepted: Result<AcceptedOffer, Error> {
        get { state.current.accepted }
        set { state.withLock { $0.accepted = newValue } }
    }
    var hold: Bool {
        get { state.current.hold }
        set { state.withLock { $0.hold = newValue } }
    }
    var pendingCalls: Int { state.current.pendingCalls }
    var maxConcurrent: Int { state.current.maxConcurrent }
    var acceptedIds: [Int] { state.current.acceptedIds }
    var declined: [Int] { state.current.declined }
    var holdAccept: Bool {
        get { state.current.holdAccept }
        set { state.withLock { $0.holdAccept = newValue } }
    }

    func release() {
        let waiting = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.hold = false
            defer { s.waiting = [] }
            return s.waiting
        }
        waiting.forEach { $0.resume() }
    }

    func waitForRequests(_ count: Int) async {
        for _ in 0..<500 where state.current.pendingCalls < count {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    func pendingOffer() async throws -> Offer? {
        let held = state.withLock { s -> Bool in
            s.pendingCalls += 1
            s.inFlight += 1
            s.maxConcurrent = max(s.maxConcurrent, s.inFlight)
            return s.hold
        }
        if held {
            await withCheckedContinuation { continuation in
                let resumeNow = state.withLock { s -> Bool in
                    guard s.hold else { return true }
                    s.waiting.append(continuation)
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        }
        return state.withLock { s in
            s.inFlight -= 1
            return s.pending
        }
    }

    func acceptOffer(id: Int) async throws -> AcceptedOffer {
        state.withLock { $0.acceptedIds.append(id) }
        while state.current.holdAccept {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return try state.current.accepted.get()
    }

    func declineOffer(id: Int) async throws {
        state.withLock { $0.declined.append(id) }
    }
}

/// A clock the test moves by hand: a sleep ends when the test advances past its deadline.
private final class VirtualClock: @unchecked Sendable {
    private struct State {
        var now: Date
        var sleepers: [(deadline: Date, continuation: CheckedContinuation<Void, Never>)] = []
    }

    private let state: Locked<State>

    init(_ start: Date) {
        state = Locked(State(now: start))
    }

    var offerClock: OfferClock {
        OfferClock(now: { [self] in state.current.now }, sleep: { [self] seconds in await sleep(seconds) })
    }

    private func sleep(_ seconds: TimeInterval) async {
        await withCheckedContinuation { continuation in
            state.withLock { $0.sleepers.append(($0.now.addingTimeInterval(seconds), continuation)) }
        }
    }

    func waitForSleepers(_ count: Int) async {
        for _ in 0..<500 where state.current.sleepers.count < count {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    func advance(by seconds: TimeInterval) {
        let due = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.now = s.now.addingTimeInterval(seconds)
            let now = s.now
            let due = s.sleepers.filter { $0.deadline <= now }.map(\.continuation)
            s.sleepers.removeAll { $0.deadline <= now }
            return due
        }
        due.forEach { $0.resume() }
    }
}

private extension OfferClock {
    /// Time stands still; sleeps never end.
    static func fixed(_ date: Date) -> OfferClock {
        OfferClock(now: { date }, sleep: { _ in try await Task.sleep(nanoseconds: UInt64.max / 2) })
    }
}
