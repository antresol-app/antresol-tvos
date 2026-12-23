import AVFoundation
import AntresolKit
import XCTest
@testable import AntresolTV

/// The player models against `scripts/mock-server.py`: its second port (which keeps its requests), started with
/// `--addons` and named by `ANTRESOL_UNIT_MOCK` (`127.0.0.1:8442` for `--port 8441`). The players are muted.
@MainActor
final class PlayerModelTests: XCTestCase {
    private var server = ""
    private var appState: AppState!
    private let coordinator = PlaybackCoordinator()

    override func setUp() async throws {
        let named = ProcessInfo.processInfo.environment["ANTRESOL_UNIT_MOCK"]
        try XCTSkipUnless(named != nil, "needs scripts/mock-server.py --addons and ANTRESOL_UNIT_MOCK")
        server = named ?? ""
        _ = try await mock("POST", "/mock/reset")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "app.antresol.tv.unit-tests"))
        defaults.removePersistentDomain(forName: "app.antresol.tv.unit-tests")
        appState = AppState(settings: AppSettings(defaults: defaults, keychain: Keychain(service: "app.antresol.tv.unit-tests")))
        try await appState.connect(to: "http://\(server)")
    }

    // MARK: - A live channel

    func testASourceStillConnectingInTheBackgroundIsNotMarkedBad() async throws {
        _ = try await mock("POST", "/mock/external-audio")
        _ = try await mock("POST", "/mock/stall-provider/40")
        // 201: its first source is the provider's own stream, then the server's relay
        let list = try await XCTUnwrap(appState.client).channels()
        let channel = try XCTUnwrap(list.channels.first { $0.id == 201 })
        UserDefaults.standard.removeObject(forKey: "tv.external.badSources.201")
        let model = LivePlayerModel(request: .init(channel: channel, channels: list.channels, filter: .all))
        model.players.forEach { $0.isMuted = true }
        model.start(appState: appState, coordinator: coordinator)
        try await wait("the first source") { model.players.contains { $0.currentItem != nil } }
        let source = try XCTUnwrap(model.externalSources.first)

        model.suspend()
        // past the 20 s a source has to start
        try await Task.sleep(for: .seconds(23))

        XCTAssertFalse(ExternalSourceMemory().isBad(source, channel: 201), "the source was marked bad")
        XCTAssertEqual(model.externalAttempt, 0, "the next source was tried")
        XCTAssertTrue(model.players.allSatisfy { $0.currentItem == nil }, "a stream was loaded in the background")
        model.stop()
    }

    // MARK: - Helpers

    private func wait(_ what: String, seconds: Double = 30, until done: () async throws -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while try await !done() {
            guard Date() < end else {
                XCTFail("timed out waiting for \(what)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    private func mock(_ method: String, _ path: String) async throws -> Data {
        var request = URLRequest(url: try XCTUnwrap(URL(string: "http://\(server)\(path)")))
        request.httpMethod = method
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, "\(method) \(path)")
        return data
    }
}
