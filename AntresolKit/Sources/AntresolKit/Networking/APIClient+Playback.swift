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

    /// Downloads a WebVTT subtitle (`SubtitleTrack.url`) with the Bearer header: the whole text,
    /// asking again while the server is still extracting it (`subtitlePart`).
    public func subtitleText(path: String) async throws -> String {
        while true {
            let part = try await subtitlePart(path: path)
            if !part.partial { return part.text }
            try await Task.sleep(nanoseconds: UInt64(part.retryAfter * 1_000_000_000))
        }
    }

    /// Downloads and parses a WebVTT subtitle, whole.
    public func subtitleCues(path: String) async throws -> [SubtitleCue] {
        WebVTT.parse(try await subtitleText(path: path))
    }

    /// The WebVTT text of a subtitle track as the server has it now. The first extraction of an
    /// embedded track reads the whole file (minutes): meanwhile the server answers `503` while it
    /// has no cue yet (waited out here, `attempts` times, as `Retry-After` says), and then with
    /// the cues read so far, marked `X-Vault-Partial: 1` (`partial`): they are asked for again
    /// after `retryAfter` until the answer is whole.
    public func subtitlePart(path: String, attempts: Int = 300) async throws -> SubtitlePart {
        var attempt = 0
        while true {
            attempt += 1
            do {
                let (data, response) = try await perform(try makeRequest(.get, path))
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
