import Foundation

// Video playback sessions and subtitles (§5).
extension APIClient {
    /// `POST /api/play/{fileId}`: asks how to play a file. Always pass caps.
    public func play(fileId: Int, _ request: PlayRequest) async throws -> PlayResponse {
        try await send(.post, "/api/play/\(fileId)", json: request)
    }

    /// `PUT /api/hls/{session}`: keepalive, every 20 s. `404` means the session is gone.
    @discardableResult
    public func keepAlive(hlsSession: String) async throws -> HLSStatus {
        try await send(.put, "/api/hls/\(hlsSession)")
    }

    /// `DELETE /api/hls/{session}`: stops a transcoding session.
    public func stop(hlsSession: String) async throws {
        try await sendWithoutResponse(.delete, "/api/hls/\(hlsSession)")
    }

    /// Downloads a WebVTT subtitle (`SubtitleTrack.url`) with the Bearer header, retrying while
    /// the server is still extracting it (`Retry-After`): the one answer, as the server has it
    /// (`subtitlePart`). For a library file's track, which can come in parts, use `followSubtitle`.
    public func subtitleText(path: String, maxAttempts: Int = 5) async throws -> String {
        try await subtitlePart(path: path, attempts: maxAttempts).text
    }

    /// Downloads and parses a WebVTT subtitle.
    public func subtitleCues(path: String) async throws -> [SubtitleCue] {
        WebVTT.parse(try await subtitleText(path: path))
    }

    /// Follows a subtitle track to its whole text, handing every answer to `onPart` (the cues read
    /// so far, then the whole; it returns false to stop, the caller is gone). A failed ask after
    /// the first answer keeps what was shown and is asked again after a growing pause
    /// (`subtitleBackoff`), at most `subtitleMaxFailures` in a row, then it stops quietly. Before
    /// the first answer, those failures throw, and so does a track that is missing or forbidden.
    /// Cancelling the task ends it (`CancellationError`).
    public func followSubtitle(
        path: String,
        pause: @Sendable (Double) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
        onPart: @Sendable (SubtitlePart) async -> Bool
    ) async throws {
        var shown = false
        var failures = 0
        while true {
            try Task.checkCancellation()
            let part: SubtitlePart
            do {
                part = try await subtitlePart(path: path, asksAgain: true)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failures += 1
                guard Self.subtitleRetryable(error), failures < Self.subtitleMaxFailures else {
                    if shown { return }
                    throw error
                }
                try await pause(Self.subtitleBackoff(failures))
                continue
            }
            failures = 0
            shown = true
            guard await onPart(part), part.partial else { return }
            try await pause(part.retryAfter)
        }
    }

    /// Failed asks in a row after which `followSubtitle` lets the track go.
    static let subtitleMaxFailures = 6

    /// The pause after the n-th failed ask in a row (n from 1): 3, 6, 12, 24, 30 s.
    static func subtitleBackoff(_ failures: Int) -> Double {
        min(3 * pow(2, Double(max(failures - 1, 0))), 30)
    }

    /// Whether another ask may succeed: no answer came, or the server had trouble, timed out or
    /// limited the rate. Not for a missing or forbidden track, or a sign-in that is gone.
    static func subtitleRetryable(_ error: Error) -> Bool {
        switch error as? APIError {
        case .transport: return true
        case .server(let status, _, _, _): return status >= 500 || status == 408 || status == 429
        default: return false
        }
    }

    /// The WebVTT text of a subtitle track as the server has it now. The first extraction of an
    /// embedded track reads the whole file (minutes): meanwhile the server answers `503` while it
    /// has no cue yet (waited out here, `attempts` times, as `Retry-After` says), and then with
    /// the cues read so far, marked `X-Vault-Partial: 1` (`partial`): they are asked for again
    /// after `retryAfter` until the answer is whole. `asksAgain`: the caller does that
    /// (`followSubtitle`), so the request says `subs-partial` and the server may answer with the
    /// cues so far at once; without it the server holds the request until the track is whole.
    public func subtitlePart(path: String, attempts: Int = 300, asksAgain: Bool = false) async throws -> SubtitlePart {
        var attempt = 0
        while true {
            attempt += 1
            do {
                var request = try makeRequest(.get, path)
                if asksAgain {
                    request.setValue(Self.capabilities + "," + Self.subtitlePartialCapability, forHTTPHeaderField: "X-Vault-Caps")
                }
                let (data, response) = try await perform(request)
                return SubtitlePart(
                    text: String(decoding: data, as: UTF8.self),
                    partial: response.value(forHTTPHeaderField: "X-Vault-Partial") == "1",
                    retryAfter: Self.subtitlePause(response.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init))
                )
            } catch let APIError.server(_, _, _, retryAfter?) where attempt < attempts {
                try await Task.sleep(nanoseconds: UInt64(Self.subtitlePause(retryAfter) * 1_000_000_000))
            }
        }
    }

    /// The `X-Vault-Caps` token of a client that asks again for a partial subtitle answer.
    static let subtitlePartialCapability = "subs-partial"

    /// How long to wait before asking again: the server's `Retry-After`, 0.5-30 s (5 s without one).
    static func subtitlePause(_ retryAfter: Double?) -> Double {
        min(max(retryAfter ?? 5, 0.5), 30)
    }
}

/// A subtitle track's text as the server has it now (`APIClient.subtitlePart`).
public struct SubtitlePart: Sendable, Equatable {
    public var text: String
    /// The extraction is still running: `text` holds the cues read so far.
    public var partial: Bool
    /// When to ask again (seconds).
    public var retryAfter: Double

    public init(text: String, partial: Bool, retryAfter: Double) {
        self.text = text
        self.partial = partial
        self.retryAfter = retryAfter
    }
}
