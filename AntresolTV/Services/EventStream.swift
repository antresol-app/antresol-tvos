import AntresolKit
import Foundation

/// The server's event stream (`GET /api/events`) as the app reads it: `URLSession`'s `bytes(for:)`
/// for the connection, the kit's `EventStreamLoop` for everything else (parsing, the reconnect waits
/// 1, 2, 4 … 60 s, the stream's own `retry:`).
///
/// The stream runs while somebody listens: whoever starts it (the offer coordinator) cancels its task
/// when the app leaves the screen and starts it again when it returns, so nothing is subscribed while
/// the app is in the background. Each connection reads the client's token and language at that moment,
/// so a profile that changed the token meanwhile is heard as itself. A `401` ends the stream after it
/// is reported (see `start`): a refused token is not tried again.
enum EventStream {
    /// Its own session: no cache or cookies, and a silent connection (the server beats every 25 s)
    /// is taken as lost after `APIClient.eventStreamIdleTimeout`.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = APIClient.eventStreamIdleTimeout
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    /// - Parameters:
    ///   - onConnected: runs for every connection that was made (the first one and every reconnect):
    ///     an offer sent while the stream was down is missed, so ask for the pending one here. It runs
    ///     on the loop's task and holds the connection's read loop: hop and return at once.
    ///   - onUnauthorized: runs when the server answers `401`, on the loop's task and not on the main
    ///     actor: `AppState` is `@MainActor`, so pass `{ Task { @MainActor in appState.handleUnauthorized() } }`
    ///     and not `appState.handleUnauthorized`. The stream ends right after it (the refused token is
    ///     never sent again): `handleUnauthorized` asks `/api/me` and signs the profile out only if that
    ///     is `401` too, so when the profile is still signed in the owner starts a new stream.
    static func start(
        client: APIClient,
        session: URLSession = EventStream.session,
        onConnected: @escaping @Sendable () -> Void = {},
        onUnauthorized: @escaping @Sendable () -> Void
    ) -> AsyncStream<ServerEvent> {
        EventStreamLoop(
            open: { try await open(client: client, session: session) },
            onConnected: onConnected,
            onUnauthorized: onUnauthorized
        ).events()
    }

    /// One connection: the bytes once the server answered `200` with an event stream.
    private static func open(client: APIClient, session: URLSession) async throws -> URLSession.AsyncBytes {
        guard let request = client.eventsRequest() else { throw EventStreamFailure.notSignedIn }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw EventStreamFailure.status(0) }
        // A `401`, another status, or a `200` that is no stream (a captive portal's page): not a connection.
        if let failure = EventStreamFailure.failure(status: http.statusCode, contentType: http.value(forHTTPHeaderField: "Content-Type")) {
            throw failure
        }
        return bytes
    }
}
