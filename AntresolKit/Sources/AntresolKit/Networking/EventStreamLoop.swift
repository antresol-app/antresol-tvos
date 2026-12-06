import Foundation

/// Why one connection of the event stream could not be made (the transport's own errors, such as a
/// lost network, come as they are).
public enum EventStreamFailure: Error, Equatable, Sendable {
    /// The server answered `401`: the token is no longer good (the app asks `handleUnauthorized`).
    case unauthorized
    /// Any other answer than `200`, or a `200` that is not an event stream (a captive portal's page).
    case status(Int)
    /// There is no token to connect with; nothing was sent.
    case notSignedIn
}

/// The event stream's life: connect, read events, and when the connection ends or fails connect again
/// after `Reconnect.delay` (1, 2, 4 … at most 60 s; the stream's `retry:` is the first wait; after a
/// connection was made the count starts again). It ends when the consumer of `events()` stops
/// listening (cancels its task, or breaks out of its loop): then the connection is closed and nothing
/// is sent again. What the app does with the stream (to run it only while on screen) is up to its owner.
///
/// The transport is injected: `open` makes one connection and returns its bytes once the server
/// answered `200` (it throws `EventStreamFailure` otherwise), `sleep` waits. Both are replaced in tests.
public struct EventStreamLoop<Bytes: AsyncSequence>: Sendable where Bytes.Element == UInt8 {
    public typealias Open = @Sendable () async throws -> Bytes
    public typealias Sleep = @Sendable (Duration) async throws -> Void

    private let open: Open
    private let sleep: Sleep
    private let onConnected: @Sendable () -> Void
    private let onUnauthorized: @Sendable () -> Void

    /// - Parameters:
    ///   - onConnected: runs after every connection that was made, the first one too. An offer sent
    ///     while the stream was down (or before it first came up) is missed, so the app asks for
    ///     pending offers here.
    ///   - onUnauthorized: runs when the server answered `401`; the loop then waits and tries again
    ///     like after any other failure (the owner stops it when the profile is gone).
    public init(
        open: @escaping Open,
        sleep: @escaping Sleep = { try await Task.sleep(for: $0) },
        onConnected: @escaping @Sendable () -> Void = {},
        onUnauthorized: @escaping @Sendable () -> Void = {}
    ) {
        self.open = open
        self.sleep = sleep
        self.onConnected = onConnected
        self.onUnauthorized = onUnauthorized
    }

    /// The events of the stream, from now on, until the listener stops.
    public func events() -> AsyncStream<ServerEvent> {
        AsyncStream { continuation in
            let task = Task { await run(continuation) }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ continuation: AsyncStream<ServerEvent>.Continuation) async {
        var attempt = 0
        var retryMs: Int?
        while !Task.isCancelled {
            do {
                let bytes = try await open()
                // A connection was made: the next failure waits the short time again.
                attempt = 0
                onConnected()
                var splitter = EventLineSplitter()
                var parser = EventStreamParser()
                for try await byte in bytes {
                    guard let line = splitter.push(byte) else { continue }
                    if let event = parser.feed(line) { continuation.yield(event) }
                    retryMs = parser.retryMs ?? retryMs
                }
            } catch EventStreamFailure.unauthorized {
                onUnauthorized()
            } catch {
                // The network, the server, the stream: all the same to the listener, try again.
            }
            if Task.isCancelled { break }
            let wait = Reconnect.delay(attempt: attempt, retryMs: retryMs)
            attempt += 1
            do { try await sleep(wait) } catch { break }
        }
        continuation.finish()
    }
}
