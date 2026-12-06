import AntresolKit
import Foundation

/// The server's event stream (`GET /api/events`) as the app reads it: `URLSession`'s `bytes(for:)`
/// for the connection, the kit's `EventStreamLoop` for everything else (parsing, the reconnect waits
/// 1, 2, 4 … 60 s, the stream's own `retry:`).
///
/// The stream runs while somebody listens: whoever starts it (the offer coordinator) cancels its task
/// when the app leaves the screen and starts it again when it returns, so nothing is subscribed while
/// the app is in the background. Each connection reads the client's token and language at that moment,
/// so a profile that changed the token meanwhile is heard as itself.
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
    ///     an offer sent while the stream was down is missed, so ask for the pending one here.
    ///   - onUnauthorized: runs when the server answers `401`; pass `AppState.handleUnauthorized`
    ///     (it asks `/api/me` and signs the profile out only if that is `401` too). The stream
    ///     itself waits and tries again, and stops when its listener does.
    static func start(
        client: APIClient,
        session: URLSession = EventStream.session,
        onConnected: @escaping @Sendable () -> Void = {},
        onUnauthorized: @escaping @Sendable () -> Void = {}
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
        if http.statusCode == 401 { throw EventStreamFailure.unauthorized }
        guard http.statusCode == 200 else { throw EventStreamFailure.status(http.statusCode) }
        // A page of a captive portal or a proxy is a 200 too, and is no stream.
        let type = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        guard type.hasPrefix("text/event-stream") else { throw EventStreamFailure.status(http.statusCode) }
        return bytes
    }
}
