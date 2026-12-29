import Foundation

/// Where a scrubber's presses have got to, tied to the song (a queue entry) they were made on:
/// presses add up until the seek is sent, and nothing pressed on one song counts for the next.
public struct ScrubTarget: Sendable {
    private var song: UUID?
    private var seconds: Double = 0

    public init() {}

    /// The position pressed to on `song`; nil when nothing was.
    public func value(for song: UUID?) -> Double? {
        song != nil && song == self.song ? seconds : nil
    }

    /// One press: `delta` seconds from where the presses on `song` got to, else from `position`.
    /// The target stays a second short of the end.
    public mutating func nudge(by delta: Double, song: UUID, position: Double, duration: Double) -> Double {
        seconds = min(max(0, (value(for: song) ?? position) + delta), max(0, duration - 1))
        self.song = song
        return seconds
    }
}
