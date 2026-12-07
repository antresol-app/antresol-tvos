import Foundation
import XCTest
@testable import AntresolKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A start from an online card of «Продолжить» that fails opens the title's page (owner decision 07.12, the same on every
/// platform) and shows the failure's words; an error the whole app answers (the session is gone, the profile is blocked
/// from here, the server is out of reach) opens nothing. `APIClient.startOnline` is the one start Home's cards go through.
final class OnlineStartFailureTests: XCTestCase {
    let base = URL(string: "http://tv.test:8420")!

    private static let ownCard = #"{"id":0,"kind":"movie","title":"Far Film","tmdbKind":"movie","tmdbId":9003,"addonId":"alpha","key":"addon:alpha:m9003"}"#
    private static let membersCard = """
    {"id":0,"kind":"series","title":"Far Show","tmdbKind":"series","tmdbId":9001,"season":2,"episode":1,"resumeSec":43,
     "addonId":"alpha","key":"addon:alpha:s9001","viewer":{"userId":4,"name":"Anna","avatar":"grad-3","positionMs":43000}}
    """

    private func start(_ json: String) throws -> OnlineStart {
        try XCTUnwrap(JSONDecoder().decode(Card.self, from: Data(json.utf8)).onlineStart)
    }

    /// A transport that cannot reach the server (or any other error it is told to throw) for the paths it is asked to.
    private final class Failing: HTTPTransport, @unchecked Sendable {
        let error: Error
        let failing: (String) -> Bool
        let fallback: MockTransport

        init(_ error: Error, on failing: @escaping (String) -> Bool, otherwise: @escaping (URLRequest) -> MockTransport.Reply) {
            self.error = error
            self.failing = failing
            self.fallback = MockTransport(otherwise)
        }

        var requests: [URLRequest] { fallback.requests }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            if failing(request.pathAndQuery) { throw error }
            return try await fallback.send(request)
        }
    }

    private func client(_ transport: HTTPTransport) -> APIClient {
        APIClient(baseURL: base, token: "t", transport: transport)
    }

    private func calls(_ transport: MockTransport) -> [String] {
        transport.requests.map { "\($0.httpMethod ?? "") \($0.pathAndQuery)" }
    }

    /// The answer of the start, split: the error and whether the page opens.
    private func failure(_ end: OnlineStartEnd, file: StaticString = #filePath, line: UInt = #line) throws -> (error: Error, opensPage: Bool) {
        guard case .failed(let error, let opensPage) = end else {
            XCTFail("the start should have failed, not \(end)", file: file, line: line)
            throw CancellationError()
        }
        return (error, opensPage)
    }

    private let run = "POST /api/addons/alpha/x/app/run"
    private let adopt = "POST /api/title/series/9001/adopt"

    // MARK: a start that fails opens the page, with the words

    func testARunTheAddonOrTheServerAnswersWithAnErrorOpensThePageWithItsWords() async throws {
        let film = try start(Self.ownCard)
        for status in [409, 500, 404] {
            let transport = MockTransport { _ in .json(#"{"error":"Words of \#(status)"}"#, status: status) }
            let (error, opensPage) = try failure(await client(transport).startOnline(film, way: "watch", maxHeight: 1080))
            XCTAssertTrue(opensPage, "\(status): the page opens")
            XCTAssertEqual((error as? APIError)?.serverMessage, "Words of \(status)", "\(status): the words to show")
            XCTAssertEqual(calls(transport), [run], "\(status): asked once, no place to take on the profile's own card")
        }
    }

    func testARunThatAnswersNothingUsableOpensThePage() async throws {
        let transport = MockTransport { _ in .json("{}") }
        let (error, opensPage) = try failure(await client(transport).startOnline(try start(Self.ownCard), way: "watch", maxHeight: nil))
        XCTAssertTrue(opensPage)
        guard case .decoding? = error as? APIError else { return XCTFail("an answer with nothing to run is a decoding failure, not \(error)") }
        XCTAssertEqual(calls(transport), [run])
    }

    func testAPlaceThatCannotBeTakenOpensThePageAndRunsNothing() async throws {
        let transport = MockTransport { _ in .json(#"{"error":"Nothing to continue from here"}"#, status: 409) }
        let (error, opensPage) = try failure(await client(transport).startOnline(try start(Self.membersCard), way: "watch", maxHeight: nil))
        XCTAssertTrue(opensPage)
        XCTAssertEqual((error as? APIError)?.serverMessage, "Nothing to continue from here")
        XCTAssertEqual(calls(transport), [adopt], "the run never starts")
    }

    func testARunErrorAfterThePlaceWasTakenOpensThePage() async throws {
        let transport = MockTransport { request in
            request.pathAndQuery == "/api/title/series/9001/adopt" ? .noContent : .json(#"{"error":"The addon did not answer"}"#, status: 502)
        }
        let (error, opensPage) = try failure(await client(transport).startOnline(try start(Self.membersCard), way: "watch", maxHeight: nil))
        XCTAssertTrue(opensPage)
        XCTAssertEqual((error as? APIError)?.serverMessage, "The addon did not answer")
        XCTAssertEqual(calls(transport), [adopt, run])
    }

    func testAMemberWithNoPlaceLeftIsNoFailureTheRunGoesOn() async throws {
        let transport = MockTransport { request in
            request.pathAndQuery == "/api/title/series/9001/adopt" ? .json("{}", status: 404) : .json(#"{"done":"Started"}"#)
        }
        let end = await client(transport).startOnline(try start(Self.membersCard), way: "watch", maxHeight: nil)
        guard case .answered(.done("Started"), _) = end else { return XCTFail("\(end)") }
        XCTAssertEqual(calls(transport), [adopt, run])
    }

    // MARK: what does not fail

    func testAPickAnswerIsNoFailureTheChooserOpensAsBefore() async throws {
        let transport = MockTransport { _ in .json(#"{"pick":true}"#) }
        let end = await client(transport).startOnline(try start(Self.ownCard), way: "watch", maxHeight: 1080)
        guard case .answered(.pick, let request) = end else { return XCTFail("a pick is an answer: \(end)") }
        XCTAssertEqual(request.quick, true, "the screen opens the chooser for a quick run's pick")
        XCTAssertEqual(request.way, "watch")
        XCTAssertEqual(request.kind, "movie")
        XCTAssertEqual(request.tmdbId, 9003)
        XCTAssertEqual(request.maxHeight, 1080)
        XCTAssertNil(request.ref, "the addon goes on from its own record")
        XCTAssertNil(request.season)
        XCTAssertEqual(calls(transport), [run])
    }

    func testARunThatPlaysOrDoesWhatWasAskedIsAnAnswer() async throws {
        let transport = MockTransport { _ in .json(#"{"input":"abc"}"#) }
        let end = await client(transport).startOnline(try start(Self.ownCard), way: "watch", maxHeight: nil)
        guard case .answered(.input("abc"), _) = end else { return XCTFail("\(end)") }
        let done = MockTransport { _ in .json(#"{"done":"Started"}"#) }
        let other = await client(done).startOnline(try start(Self.ownCard), way: "watch", maxHeight: nil)
        guard case .answered(.done("Started"), _) = other else { return XCTFail("\(other)") }
    }

    // MARK: errors the whole app answers open nothing

    func testASessionThatIsGoneOpensNoPageOnTheRunOrOnTheTake() async throws {
        let onRun = MockTransport { _ in .json(#"{"error":"Sign in required"}"#, status: 401) }
        let (runError, runOpens) = try failure(await client(onRun).startOnline(try start(Self.ownCard), way: "watch", maxHeight: nil))
        XCTAssertFalse(runOpens)
        XCTAssertEqual((runError as? APIError)?.statusCode, 401)
        XCTAssertEqual((runError as? APIError)?.serverMessage, "Sign in required", "the words still show")

        let onTake = MockTransport { _ in .json(#"{"error":"Sign in required"}"#, status: 401) }
        let (takeError, takeOpens) = try failure(await client(onTake).startOnline(try start(Self.membersCard), way: "watch", maxHeight: nil))
        XCTAssertFalse(takeOpens)
        XCTAssertEqual((takeError as? APIError)?.statusCode, 401)
        XCTAssertEqual(calls(onTake), [adopt], "nothing runs")
    }

    func testAProfileBlockedFromHereOpensNoPageOnTheRunOrOnTheTake() async throws {
        let blocked = #"{"error":"A profile without a password cannot sign in from outside","code":"remote-passwordless"}"#
        let onRun = MockTransport { _ in .json(blocked, status: 403) }
        let (runError, runOpens) = try failure(await client(onRun).startOnline(try start(Self.ownCard), way: "watch", maxHeight: nil))
        XCTAssertFalse(runOpens)
        XCTAssertEqual((runError as? APIError)?.code, "remote-passwordless")

        let onTake = MockTransport { _ in .json(blocked, status: 403) }
        let (_, takeOpens) = try failure(await client(onTake).startOnline(try start(Self.membersCard), way: "watch", maxHeight: nil))
        XCTAssertFalse(takeOpens)
        XCTAssertEqual(calls(onTake), [adopt])

        // a 403 that is only «not allowed» is the page's own business: it opens
        let refused = MockTransport { _ in .json(#"{"error":"Not allowed"}"#, status: 403) }
        let (_, refusedOpens) = try failure(await client(refused).startOnline(try start(Self.ownCard), way: "watch", maxHeight: nil))
        XCTAssertTrue(refusedOpens)
    }

    func testAServerOutOfReachOpensNoPageOnTheRunOrOnTheTake() async throws {
        for code in [URLError.Code.notConnectedToInternet, .cannotFindHost, .timedOut, .cannotConnectToHost] {
            let onRun = Failing(URLError(code), on: { $0.hasSuffix("/app/run") }, otherwise: { _ in .noContent })
            let (runError, runOpens) = try failure(await client(onRun).startOnline(try start(Self.ownCard), way: "watch", maxHeight: nil))
            XCTAssertFalse(runOpens, "\(code.rawValue): run")
            guard case .transport? = runError as? APIError else { return XCTFail("\(code.rawValue): \(runError)") }

            let onTake = Failing(URLError(code), on: { $0.hasSuffix("/adopt") }, otherwise: { _ in .json(#"{"done":"Started"}"#) })
            let (_, takeOpens) = try failure(await client(onTake).startOnline(try start(Self.membersCard), way: "watch", maxHeight: nil))
            XCTAssertFalse(takeOpens, "\(code.rawValue): take")
            XCTAssertEqual(onTake.requests.count, 0, "\(code.rawValue): nothing ran after the place failed")
        }
    }

    func testWhatOpensThePageAfterAFailure() {
        func opens(_ error: Error) -> Bool { OnlineStart.opensPage(after: error) }
        XCTAssertTrue(opens(APIError.server(status: 409, message: "No", code: nil, retryAfter: nil)))
        XCTAssertTrue(opens(APIError.server(status: 500, message: nil, code: nil, retryAfter: nil)))
        XCTAssertTrue(opens(APIError.server(status: 404, message: nil, code: nil, retryAfter: nil)))
        XCTAssertTrue(opens(APIError.server(status: 403, message: "No", code: "other", retryAfter: nil)))
        XCTAssertTrue(opens(APIError.decoding("empty")))
        XCTAssertFalse(opens(APIError.unauthorized(message: nil)))
        XCTAssertFalse(opens(APIError.server(status: 403, message: nil, code: "remote-passwordless", retryAfter: nil)))
        XCTAssertTrue(opens(APIError.server(status: 500, message: nil, code: "remote-passwordless", retryAfter: nil)), "the code counts on a 403 only")
        XCTAssertFalse(opens(APIError.transport("offline", hostUnreachable: true)))
        XCTAssertFalse(opens(APIError.transport("timed out")))
        XCTAssertFalse(opens(URLError(.notConnectedToInternet)))
        XCTAssertFalse(opens(CancellationError()))
    }

    func testAnAppWideErrorIsTheSessionTheBlockedProfileOrTheServerOutOfReach() {
        XCTAssertTrue(APIError.unauthorized(message: nil).isAppWide)
        XCTAssertTrue(APIError.server(status: 403, message: nil, code: "remote-passwordless", retryAfter: nil).isAppWide)
        XCTAssertTrue(APIError.transport("x").isAppWide)
        XCTAssertFalse(APIError.server(status: 403, message: nil, code: nil, retryAfter: nil).isAppWide)
        XCTAssertFalse(APIError.server(status: 409, message: nil, code: nil, retryAfter: nil).isAppWide)
        XCTAssertFalse(APIError.decoding("x").isAppWide)
        XCTAssertFalse(APIError.invalidURL("x").isAppWide)
    }
}
