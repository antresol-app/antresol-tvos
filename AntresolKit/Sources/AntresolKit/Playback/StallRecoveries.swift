import Foundation

/// How often a stalled live stream is opened again on one channel: a couple of times, counted
/// anew once it has played on for a while. Times are seconds on one monotonic clock.
public struct StallRecoveries: Sendable {
    public static let limit = 2
    public static let healthyStretch: TimeInterval = 60

    private var count = 0
    private var playingSince: TimeInterval?

    public init() {}

    /// The stream plays (called again while it does: the stretch keeps its start).
    public mutating func playing(at now: TimeInterval) {
        if playingSince == nil { playingSince = now }
    }

    /// The stream stopped playing: it waits for data, or was paused.
    public mutating func interrupted(at now: TimeInterval) {
        if let since = playingSince, now - since >= Self.healthyStretch { count = 0 }
        playingSince = nil
    }

    /// The stream is stuck: true when it may be opened again (and counts it).
    public mutating func reopen() -> Bool {
        guard count < Self.limit else { return false }
        count += 1
        return true
    }
}
