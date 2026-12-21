/// When channel up / down asks the server for the new channel: at once after a single press, and a
/// moment later when the press follows another closely, so that running through the list tunes only
/// the channel it stops on. The banner does not wait for this.
public struct ZapPacing: Sendable {
    /// A press this soon after the one before it is part of a run.
    public static let window: Duration = .milliseconds(600)
    /// How long a press of a run waits for the next one.
    public static let debounce: Duration = .milliseconds(300)

    private var last: ContinuousClock.Instant?

    public init() {}

    /// How long the tune of the press made at `now` waits.
    public mutating func delay(at now: ContinuousClock.Instant) -> Duration {
        defer { last = now }
        guard let last, last.duration(to: now) < Self.window else { return .zero }
        return Self.debounce
    }
}
