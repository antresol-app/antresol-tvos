import Foundation
import XCTest
@testable import AntresolKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// «Экономия трафика»: what the switch changes in what the app asks the server for.
final class DataSaverTests: XCTestCase {
    private let base = URL(string: "http://tv.test:8420")!

    private func defaults() -> UserDefaults { UserDefaults(suiteName: UUID().uuidString)! }

    private func client(_ transport: MockTransport) -> APIClient {
        APIClient(baseURL: base, token: "t", transport: transport)
    }

    private static let playBody = #"{"mode":"remux","url":"/api/hls/s1/index.m3u8","startSec":0,"durationMs":60046,"audioIndex":1,"audio":[],"subtitles":[],"quality":{"selected":"480","applied":"480","remote":false},"hlsComplete":true}"#

    private func fileTransport() -> MockTransport {
        MockTransport { request in
            switch (request.httpMethod ?? "", request.url?.path ?? "") {
            case ("POST", "/api/auth/media-key"):
                return .json(#"{"key":"mk1","expiresAt":"2099-01-01T00:00:00Z"}"#)
            case ("POST", "/api/play/12"):
                return .json(Self.playBody)
            default:
                return .noContent
            }
        }
    }

    // MARK: The switch

    func testIsOffUntilSwitchedOn() {
        let d = defaults()
        XCTAssertFalse(DataSaver.isOn(d))
        d.set(true, forKey: DataSaver.key)
        XCTAssertTrue(DataSaver.isOn(d))
        d.set(false, forKey: DataSaver.key)
        XCTAssertFalse(DataSaver.isOn(d))
        // next to the quality choice, in the same store
        XCTAssertEqual(DataSaver.key, "player.dataSaver")
    }

    // MARK: What is asked for

    func testEffectiveQualityIsFourEightyWhenOn() {
        for quality in VideoQuality.allCases {
            XCTAssertEqual(DataSaver.effectiveQuality(quality, on: true), .p480, "\(quality)")
            XCTAssertEqual(DataSaver.effectiveQuality(quality, on: false), quality, "\(quality)")
            XCTAssertEqual(DataSaver.effectiveLiveQuality(quality, on: true), .p480, "\(quality)")
            XCTAssertEqual(DataSaver.effectiveLiveQuality(quality, on: false), quality, "\(quality)")
        }
        // «Авто» sends no quality at all: with the saver on it sends 480; off, it stays none
        XCTAssertEqual(DataSaver.effectiveQuality(nil, on: true), .p480)
        XCTAssertNil(DataSaver.effectiveQuality(nil, on: false))
        XCTAssertEqual(DataSaver.quality.rawValue, "480")
    }

    func testCapsCarryFourEightyAndTwoMbitWhenOn() {
        let base = DeviceCaps.appleTV()
        XCTAssertEqual(base.maxBitrate, 0, "the device's own caps have no bitrate cap")
        XCTAssertEqual(DataSaver.caps(base, on: false), base)
        let on = DataSaver.caps(base, on: true)
        XCTAssertEqual(on.maxHeight, 480)
        XCTAssertEqual(on.maxBitrate, 2_000_000, "0 is «no cap»: the saver's replaces it, it does not stay the lower number")
        XCTAssertEqual(on.videoCodecs, base.videoCodecs)
        XCTAssertEqual(on.audioCodecs, base.audioCodecs)
        XCTAssertEqual(on.containers, base.containers)
        XCTAssertEqual(on.hevcNeedsHvc1, base.hevcNeedsHvc1)

        // a cap the caps already had stays when it is lower, and is cut when it is higher
        let lower = DeviceCaps(videoCodecs: ["h264"], audioCodecs: ["aac"], containers: ["mp4"], maxHeight: 360, maxBitrate: 1_000_000)
        XCTAssertEqual(DataSaver.caps(lower, on: true).maxHeight, 360)
        XCTAssertEqual(DataSaver.caps(lower, on: true).maxBitrate, 1_000_000)
        let higher = DeviceCaps(videoCodecs: ["h264"], audioCodecs: ["aac"], containers: ["mp4"], maxHeight: 1080, maxBitrate: 8_000_000)
        XCTAssertEqual(DataSaver.caps(higher, on: true).maxHeight, 480)
        XCTAssertEqual(DataSaver.caps(higher, on: true).maxBitrate, 2_000_000)
        // none at all
        let bare = DeviceCaps(videoCodecs: ["h264"], audioCodecs: ["aac"], containers: ["mp4"])
        XCTAssertEqual(DataSaver.caps(bare, on: true).maxHeight, 480)
        XCTAssertEqual(DataSaver.caps(bare, on: true).maxBitrate, 2_000_000)
    }

    func testAnAddonIsToldNoTallerThanFourEighty() {
        XCTAssertEqual(DataSaver.height(2160, on: true), 480)
        XCTAssertEqual(DataSaver.height(1080, on: true), 480)
        XCTAssertEqual(DataSaver.height(360, on: true), 360, "never raised")
        XCTAssertEqual(DataSaver.height(2160, on: false), 2160)
        let run = WayRunRequest(way: "alpha/watch", target: WayTarget(kind: "movie", tmdbId: 7, inLibrary: false),
                                maxHeight: DataSaver.height(2160, on: true), quick: true)
        XCTAssertEqual(run.maxHeight, 480)
    }

    // MARK: On the wire

    // A library file's `/api/play`: «480» and the caps, as the server reads them; the pick is kept and asked
    // again when the saver goes off (the switch is read at every request).
    func testThePlayRequestCarriesFourEightyAndTheCaps() async throws {
        let transport = fileTransport()
        let api = client(transport)
        let saver = Locked(true)
        let session = VideoPlaybackSession(client: api, mediaKeys: MediaKeyStore(client: api), fileId: 12,
                                           caps: .appleTV(), dataSaver: { saver.current }, keepAliveInterval: 3600)
        let pick = PlaybackOptions(quality: .p1080)

        _ = try await session.start(at: 0, options: pick)
        var play = try XCTUnwrap(transport.requests.last { $0.url?.path == "/api/play/12" }?.bodyJSON)
        XCTAssertEqual(play["quality"] as? String, "480")
        var caps = try XCTUnwrap(play["caps"] as? [String: Any])
        XCTAssertEqual(caps["maxHeight"] as? Int, 480)
        XCTAssertEqual(caps["maxBitrate"] as? Int, 2_000_000)
        XCTAssertEqual(caps["hevcNeedsHvc1"] as? Bool, true)
        let kept = await session.options
        XCTAssertEqual(kept.quality, .p1080, "the saved choice is not touched")

        // «Авто» (no quality) is 480 too; a new request while the saver is on stays on it
        _ = try await session.start(at: 30, options: PlaybackOptions())
        play = try XCTUnwrap(transport.requests.last { $0.url?.path == "/api/play/12" }?.bodyJSON)
        XCTAssertEqual(play["quality"] as? String, "480")

        // off again: the next request is the pick as it was, and the device's caps
        saver.withLock { $0 = false }
        _ = try await session.start(at: 30, options: pick)
        play = try XCTUnwrap(transport.requests.last { $0.url?.path == "/api/play/12" }?.bodyJSON)
        XCTAssertEqual(play["quality"] as? String, "1080")
        caps = try XCTUnwrap(play["caps"] as? [String: Any])
        XCTAssertEqual(caps["maxBitrate"] as? Int, 0)
        XCTAssertEqual(caps["maxHeight"] as? Int, 2160)
        _ = try await session.start(at: 30, options: PlaybackOptions())
        play = try XCTUnwrap(transport.requests.last { $0.url?.path == "/api/play/12" }?.bodyJSON)
        XCTAssertNil(play["quality"], "«Авто» sends none")
        await session.stop()
    }

    func testTheSwitchIsOffUnlessTheSessionIsToldOtherwise() async throws {
        let transport = fileTransport()
        let api = client(transport)
        let session = VideoPlaybackSession(client: api, mediaKeys: MediaKeyStore(client: api), fileId: 12, keepAliveInterval: 3600)
        _ = try await session.start(at: 0, options: PlaybackOptions(quality: .p720))
        let play = try XCTUnwrap(transport.requests.last { $0.url?.path == "/api/play/12" }?.bodyJSON)
        XCTAssertEqual(play["quality"] as? String, "720")
        await session.stop()
    }

    // The core's input player asks through its requester with the same body.
    func testAnInputPlayRequestCarriesFourEightyAndTheCaps() async throws {
        let transport = MockTransport { request in
            request.pathAndQuery == "/api/auth/media-key" ? .json(#"{"key":"mk1","expiresAt":"2099-01-01T00:00:00Z"}"#) : .noContent
        }
        let api = client(transport)
        let asked = Locked<[PlayRequest]>([])
        let session = VideoPlaybackSession(client: api, mediaKeys: MediaKeyStore(client: api), caps: .appleTV(),
                                           dataSaver: { true }) { request in
            asked.withLock { $0.append(request) }
            return try JSONDecoder().decode(PlayResponse.self, from: Data(#"{"mode":"direct","url":"/api/play/input/ab12/direct","durationMs":60000}"#.utf8))
        }
        _ = try await session.start(at: 0)
        let request = try XCTUnwrap(asked.current.first)
        XCTAssertEqual(request.quality, .p480)
        XCTAssertEqual(request.caps.maxHeight, 480)
        XCTAssertEqual(request.caps.maxBitrate, 2_000_000)
        // and what goes to `POST /api/play/input/{id}` is that body
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: APIClient.encoder.encode(request)) as? [String: Any])
        XCTAssertEqual(json["quality"] as? String, "480")
        XCTAssertEqual((json["caps"] as? [String: Any])?["maxBitrate"] as? Int, 2_000_000)
    }

    func testAnInputPlayIsPostedWithFourEightyToTheInputPath() async throws {
        let transport = MockTransport { request in
            request.url?.path == "/api/play/input/ab12" ? .json(#"{"mode":"direct","url":"/api/play/input/ab12/direct","durationMs":1}"#) : .noContent
        }
        let api = client(transport)
        let request = PlayRequest(caps: DataSaver.caps(.appleTV(), on: true), startSec: 0,
                                  quality: DataSaver.effectiveQuality(.original, on: true))
        _ = try await api.startInputPlay(id: "ab12", request)
        let sent = try XCTUnwrap(transport.requests.first { $0.url?.path == "/api/play/input/ab12" }?.bodyJSON)
        XCTAssertEqual(sent["quality"] as? String, "480")
        XCTAssertEqual((sent["caps"] as? [String: Any])?["maxHeight"] as? Int, 480)
    }

    // A live channel's master asks for `q=480`, and so does the read of what that applies.
    func testALiveChannelAsksForFourEighty() async throws {
        let transport = MockTransport { request in
            request.url?.path == "/api/channels/live/quality"
                ? .json(#"{"selected":"480","applied":"480","remote":false}"#)
                : .json("#EXTM3U\n", headers: ["X-Antresol-Quality": "480"])
        }
        let api = client(transport)
        let sent = DataSaver.effectiveLiveQuality(.auto, on: true)
        let stream = try await api.startLiveStream(id: 2, mediaKey: "k", quality: sent)
        XCTAssertEqual(stream.url.absoluteString, "http://tv.test:8420/api/channels/live/2/index.m3u8?q=480&mk=k")
        _ = try await api.liveChannelQuality(sent)
        XCTAssertEqual(transport.requests.map(\.pathAndQuery), [
            "/api/channels/live/2/index.m3u8?q=480&mk=k", "/api/channels/live/quality?q=480",
        ])
        // off: «Авто» sends no q
        let off = DataSaver.effectiveLiveQuality(.auto, on: false)
        XCTAssertEqual(ServerURLs(baseURL: base).liveChannel(id: 2, mediaKey: "k", quality: off)?.absoluteString,
                       "http://tv.test:8420/api/channels/live/2/index.m3u8?mk=k")
    }
}
