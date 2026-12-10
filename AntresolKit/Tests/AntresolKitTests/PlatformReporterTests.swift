import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import AntresolKit

/// The platform of a token signed in before the app said it: sent once per profile and server, and only
/// marked as sent when the server took it.
final class PlatformReporterTests: XCTestCase {
    let base = URL(string: "http://tv.test:8420")!
    private var suites: [String] = []

    private func makeDefaults() -> UserDefaults {
        let name = "PlatformReporterTests.\(UUID().uuidString)"
        suites.append(name)
        return UserDefaults(suiteName: name)!
    }

    override func tearDown() {
        for name in suites { UserDefaults().removePersistentDomain(forName: name) }
        suites = []
        super.tearDown()
    }

    private func patches(_ transport: MockTransport) -> [URLRequest] {
        transport.requests.filter { $0.httpMethod == "PATCH" && $0.pathAndQuery == "/api/me/device" }
    }

    func testReportedOnceAndNotAgainAfterSuccess() async throws {
        let transport = MockTransport { _ in .noContent }
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        let defaults = makeDefaults()
        let reporter = PlatformReporter(defaults: defaults)

        XCTAssertFalse(reporter.isReported(serverId: "srv-1", userId: 7))
        let first = await reporter.reportIfNeeded(client: client, platform: "tvos", serverId: "srv-1", userId: 7)
        XCTAssertTrue(first)
        XCTAssertTrue(reporter.isReported(serverId: "srv-1", userId: 7))
        XCTAssertTrue(defaults.bool(forKey: "device.platformSent.srv-1.7"))
        XCTAssertEqual(patches(transport).count, 1)
        XCTAssertEqual(patches(transport).first?.bodyJSON?["platform"] as? String, "tvos")

        // the next start (a new reporter over the same defaults) and every later sign-in: no more calls
        let again = PlatformReporter(defaults: defaults)
        for _ in 0..<3 {
            let sent = await again.reportIfNeeded(client: client, platform: "tvos", serverId: "srv-1", userId: 7)
            XCTAssertFalse(sent)
        }
        XCTAssertEqual(patches(transport).count, 1, "sent once, not again after success")
    }

    func testTheFlagBelongsToTheServerAndTheProfile() async throws {
        let transport = MockTransport { _ in .noContent }
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        let reporter = PlatformReporter(defaults: makeDefaults())
        await reporter.reportIfNeeded(client: client, platform: "tvos", serverId: "srv-1", userId: 7)
        await reporter.reportIfNeeded(client: client, platform: "tvos", serverId: "srv-1", userId: 8)
        await reporter.reportIfNeeded(client: client, platform: "tvos", serverId: "srv-2", userId: 7)
        XCTAssertEqual(patches(transport).count, 3, "another profile or server has its own token")
        XCTAssertTrue(reporter.isReported(serverId: "srv-1", userId: 8))
        XCTAssertTrue(reporter.isReported(serverId: "srv-2", userId: 7))
        XCTAssertFalse(reporter.isReported(serverId: "srv-2", userId: 8))
    }

    /// An older server (404 or 405) goes on working and is asked again at the next start, so one that
    /// is updated later still learns it.
    func testAnOlderServerIsSilentlyLeftAloneAndAskedAgainLater() async throws {
        for status in [404, 405] {
            let answer = Locked<Int>(status)
            let transport = MockTransport { _ in
                let code = answer.current
                return code == 204 ? .noContent : .json(#"{"error":"not found"}"#, status: code)
            }
            let client = APIClient(baseURL: base, token: "t", transport: transport)
            let reporter = PlatformReporter(defaults: makeDefaults())

            let first = await reporter.reportIfNeeded(client: client, platform: "tvos", serverId: "srv", userId: 1)
            XCTAssertFalse(first)
            XCTAssertFalse(reporter.isReported(serverId: "srv", userId: 1), "\(status): no flag, nothing thrown")

            let second = await reporter.reportIfNeeded(client: client, platform: "tvos", serverId: "srv", userId: 1)
            XCTAssertFalse(second)
            XCTAssertEqual(patches(transport).count, 2, "\(status): asked again at the next start")

            answer.withLock { $0 = 204 }
            let updated = await reporter.reportIfNeeded(client: client, platform: "tvos", serverId: "srv", userId: 1)
            XCTAssertTrue(updated, "the server was updated meanwhile")
            XCTAssertTrue(reporter.isReported(serverId: "srv", userId: 1))
        }
    }

    func testAFailedRequestLeavesTheFlagUnsetWithoutThrowing() async throws {
        for status in [401, 500, 503] {
            let transport = MockTransport { _ in .json(#"{"error":"later"}"#, status: status) }
            let client = APIClient(baseURL: base, token: "t", transport: transport)
            let reporter = PlatformReporter(defaults: makeDefaults())
            let sent = await reporter.reportIfNeeded(client: client, platform: "tvos", serverId: "srv", userId: 1)
            XCTAssertFalse(sent)
            XCTAssertFalse(reporter.isReported(serverId: "srv", userId: 1), "\(status)")
        }
    }

    /// Several sign-in paths can publish `signedIn` at once (a restore, a refreshed profile): one request.
    func testCallsAtTheSameTimeSendOneRequest() async throws {
        let gate = Locked<CheckedContinuation<Void, Never>?>(nil)
        let transport = MockTransport { _ in .noContent }
        transport.beforeReply = { _ in
            await withCheckedContinuation { continuation in gate.withLock { $0 = continuation } }
        }
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        let reporter = PlatformReporter(defaults: makeDefaults())

        let first = Task { await reporter.reportIfNeeded(client: client, platform: "tvos", serverId: "srv", userId: 1) }
        for _ in 0..<500 where gate.current == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertNotNil(gate.current, "the first request is on its way")

        let second = await reporter.reportIfNeeded(client: client, platform: "tvos", serverId: "srv", userId: 1)
        XCTAssertFalse(second, "one is already running for this profile")
        gate.withLock { $0?.resume(); $0 = nil }
        let firstTook = await first.value
        XCTAssertTrue(firstTook)
        XCTAssertEqual(patches(transport).count, 1)
    }
}
