import Foundation

/// Why one connection of the event stream could not be made (the transport's own errors, such as a
/// lost network, come as they are).
public enum EventStreamFailure: Error, Equatable, Sendable {
    /// The server answered `401`: the token is no longer good. The stream reports it (`onUnauthorized`)
    /// and ends; it never asks again with a token the server refused.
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
/// is sent again. It also ends, after `onUnauthorized`, when the server answers `401`: the token is
/// refused, so it is not tried again; the owner starts a new stream when it has a session. What the
/// app does with the stream (to run it only while on screen) is up to its owner.
///
/// The loop starts when `events()` is called, not when the result is first iterated: an `AsyncStream`
/// that is never iterated or cancelled keeps running, so the owner always holds the task that listens.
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
    ///   - onUnauthorized: runs when the server answered `401`; the stream ends right after it
    ///     (`events()` finishes). It runs on the loop's own task, not on the main actor.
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
                // The token is refused: say so and stop. Asking again with it helps nobody; the owner
                // decides (through the usual `handleUnauthorized`) and starts a new stream if it can.
                onUnauthorized()
                continuation.finish()
                return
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

extension EventStreamFailure {
    /// What a response means for the stream: nil for a `200` whose `Content-Type` is `text/event-stream`;
    /// `.unauthorized` for a `401`; `.status` for anything else, a `200` that is no event stream (a captive
    /// portal's page) included. The app's `open` asks this of every response.
    public static func failure(status: Int, contentType: String?) -> EventStreamFailure? {
        if status == 401 { return .unauthorized }
        guard status == 200 else { return .status(status) }
        let type = contentType?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        return type.hasPrefix("text/event-stream") ? nil : .status(status)
    }
}
