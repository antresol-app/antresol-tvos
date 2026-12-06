import Foundation

/// How long the event stream waits before it connects again.
public enum Reconnect {
    /// The first wait when the stream said nothing (`retry:`).
    public static let initialDelay: Duration = .seconds(1)
    /// No wait is longer than this, whatever the count.
    public static let maxDelay: Duration = .seconds(60)

    /// The wait before attempt `attempt` (0 is the first one after a connection): the stream's own
    /// `retry:` (`retryMs`) or one second, doubled for every failed attempt, at most a minute.
    /// 1, 2, 4, 8, 16, 32, 60, 60 … without a `retry:`.
    public static func delay(attempt: Int, retryMs: Int?) -> Duration {
        var delay = initialDelay
        if let retryMs, retryMs > 0 { delay = .milliseconds(retryMs) }
        var step = 0
        while step < attempt, delay < maxDelay {
            delay = delay * 2
            step += 1
        }
        return min(delay, maxDelay)
    }
}

/// The app's event stream, ended by itself (a `401`) and opened again while the profile stays signed in:
/// each restart waits longer (`Reconnect.delay`: 1, 2, 4 … 60 s). Only a connection, another client (a
/// profile change) or none (sign-out, background) starts the count again; a plain restart never does.
@MainActor
public final class StreamRefusals {
    private weak var client: APIClient?
    private var count = 0

    public init() {}

    /// The stream is opened for `client` (nil: closed). Another client than the last one starts the count again.
    public func opening(for client: APIClient?) {
        guard client !== self.client || client == nil else { return }
        self.client = client
        count = 0
    }

    /// The stream connected: the next refusal waits the first delay again.
    public func connected() {
        count = 0
    }

    /// The wait before the stream that just ended is opened again; every call counts one more refusal.
    public func nextWait() -> Duration {
        defer { count += 1 }
        return Reconnect.delay(attempt: count, retryMs: nil)
    }
}
