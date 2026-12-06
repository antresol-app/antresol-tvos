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
