import Foundation
import XCTest
@testable import AntresolKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class ClientTests: XCTestCase {
    let base = URL(string: "http://tv.test:8420")!

    func testHeadersAndBody() async throws {
        let transport = MockTransport { _ in .json(#"{"token":"t0k","user":{"id":1,"name":"Admin","avatar":"grad-1"}}"#) }
        let client = APIClient(baseURL: base, language: "ru-RU", transport: transport)
        let device = DeviceInfo(id: "device-1234", name: "Living Room", model: "AppleTV14,1", version: "1.0", platform: "tvos")
        try await client.signIn(userId: 1, password: "", device: device)
        XCTAssertEqual(client.token, "t0k")

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.pathAndQuery, "/api/auth/token")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Language"), "ru")
        XCTAssertNil(request.value(forHTTPHeaderField: "Origin"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let body = try XCTUnwrap(request.bodyJSON)
        XCTAssertEqual(body["userId"] as? Int, 1)
        XCTAssertNil(body["password"], "an empty password is omitted")
        XCTAssertEqual((body["device"] as? [String: Any])?["id"] as? String, "device-1234")
        XCTAssertEqual((body["device"] as? [String: Any])?["platform"] as? String, "tvos", "the sign-in says what the app runs on")

        _ = try? await client.me()
        XCTAssertEqual(transport.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer t0k")
    }

    /// `PATCH /api/me/device`: the platform of a token signed in before the app said it. A server without
    /// the call (`404`, `405`) is an answer, not an error; anything else throws.
    func testReportPlatformRequestAndOlderServers() async throws {
        let transport = MockTransport { _ in .noContent }
        let client = APIClient(baseURL: base, token: "t0k", transport: transport)
        let taken = try await client.reportPlatform("tvos")
        XCTAssertTrue(taken)
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "PATCH")
        XCTAssertEqual(request.pathAndQuery, "/api/me/device")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer t0k")
        XCTAssertEqual(request.bodyJSON as? [String: String], ["platform": "tvos"])

        for status in [404, 405] {
            let older = MockTransport { _ in .json(#"{"error":"not found"}"#, status: status) }
            let answer = try await APIClient(baseURL: base, token: "t", transport: older).reportPlatform("tvos")
            XCTAssertFalse(answer, "an older server (\(status)) is not told, and that is no error")
        }
        for status in [400, 401, 403, 500] {
            let failing = MockTransport { _ in .json(#"{"error":"no"}"#, status: status) }
            do {
                _ = try await APIClient(baseURL: base, token: "t", transport: failing).reportPlatform("tvos")
                XCTFail("\(status) must throw")
            } catch let error as APIError {
                XCTAssertEqual(error.statusCode, status)
            }
        }
    }

    /// «Отдельная история на этом устройстве»: the web's requests, and the state in `/api/me`.
    func testSeparateHistoryRequests() async throws {
        let transport = MockTransport { request in
            switch (request.httpMethod, request.pathAndQuery) {
            case ("GET", "/api/me/managed"):
                return .json(#"{"items":[{"id":12,"name":"Гостиная","avatar":"grad-2","devices":[{"id":5,"kind":"native","name":"TV","model":"X"}]}]}"#)
            case ("POST", "/api/me/managed"):
                return .json(#"{"id":13,"name":"Кухня","avatar":"grad-3","devices":[]}"#, status: 201)
            case ("PUT", _):
                let on = (request.bodyJSON?["separate"] as? Bool) == true
                return .json(on ? #"{"id":5,"history":{"id":13,"name":"Кухня"}}"# : #"{"id":5,"history":null}"#)
            default:
                return .json(#"{"id":7,"name":"A","deviceHistory":{"id":13,"name":"Кухня"}}"#)
            }
        }
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        let list = try await client.managedAccounts()
        XCTAssertEqual(list, [ManagedAccount(id: 12, name: "Гостиная", avatar: "grad-2", deviceCount: 1)])
        let created = try await client.createManagedAccount(name: "Кухня")
        let on = try await client.setDeviceHistory(.on(accountId: created.id))
        XCTAssertEqual(on, HistoryRef(id: 13, name: "Кухня"))
        let off = try await client.setDeviceHistory(.off(merge: true))
        XCTAssertNil(off)
        let me = try await client.me()
        XCTAssertEqual(me.deviceHistory, HistoryRef(id: 13, name: "Кухня"))

        let requests = transport.requests
        XCTAssertEqual(requests[1].bodyJSON?["name"] as? String, "Кухня")
        XCTAssertEqual(requests[2].pathAndQuery, "/api/me/devices/current/history")
        XCTAssertEqual(requests[2].bodyJSON?["accountId"] as? Int, 13)
        XCTAssertNil(requests[2].bodyJSON?["merge"])
        XCTAssertEqual(requests[3].bodyJSON?["separate"] as? Bool, false)
        XCTAssertEqual(requests[3].bodyJSON?["merge"] as? Bool, true)
        XCTAssertNil(requests[3].bodyJSON?["accountId"])
    }

    func testTokenIsOnlySentToTheServerOrigin() {
        let client = APIClient(baseURL: base, token: "secret", language: "en")
        let own = URL(string: "http://tv.test:8420/api/images/abc")!
        XCTAssertEqual(client.authorizationHeaders(for: own)["Authorization"], "Bearer secret")
        XCTAssertEqual(client.authorizationHeaders(for: URL(string: "HTTP://TV.test:8420/x")!)["Authorization"], "Bearer secret")
        for foreign in ["https://image.tmdb.org/t/p/w500/a.jpg", "http://tv.test:8096/x", "https://tv.test:8420/x", "http://evil.test:8420/x"] {
            let headers = client.authorizationHeaders(for: URL(string: foreign)!)
            XCTAssertNil(headers["Authorization"], foreign)
            XCTAssertEqual(headers["Accept-Language"], "en")
        }
        let defaultPort = APIClient(baseURL: URL(string: "https://media.example.com")!, token: "t")
        XCTAssertNotNil(defaultPort.authorizationHeaders(for: URL(string: "https://media.example.com:443/api/images/1")!)["Authorization"])
    }

    func testBodylessMutationHasNoContentType() async throws {
        let transport = MockTransport { _ in .noContent }
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        try await client.setInWatchlist(itemId: 19, true)
        try await client.setInWatchlist(itemId: 19, false)
        XCTAssertEqual(transport.requests.map(\.httpMethod), ["POST", "DELETE"])
        XCTAssertNil(transport.requests[0].value(forHTTPHeaderField: "Content-Type"))
        XCTAssertNil(transport.requests[0].httpBody)
    }

    /// The player starts at 0 only on the server's "no progress" answer. A failed request
    /// throws instead of looking like one, so the saved position is not written over.
    func testFailedProgressRequestIsNotNoProgress() async throws {
        let transport = MockTransport { request in
            switch request.url?.path {
            case "/api/progress/1":
                return .json(#"{"positionMs":0,"durationMs":0,"finished":false,"locator":"","fraction":0,"updatedAt":null}"#)
            case "/api/progress/2":
                return .json(#"{"positionMs":15000,"durationMs":60046,"finished":false,"updatedAt":"2026-11-04T20:04:15.573Z"}"#)
            default:
                return .json(#"{"error":"Server is busy"}"#, status: 503)
            }
        }
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        let none = try await client.progress(itemId: 1)
        XCTAssertFalse(none.exists)
        XCTAssertEqual(ResumePolicy.videoStartSec(none), 0)
        let saved = try await client.progress(itemId: 2)
        XCTAssertEqual(ResumePolicy.videoStartSec(saved), 15)
        do {
            _ = try await client.progress(itemId: 3)
            XCTFail("a failed request must throw, not read as no progress")
        } catch let error as APIError {
            XCTAssertEqual(error.statusCode, 503)
        }
    }

    /// Try Again after the error screen: while the item's saved position has not arrived
    /// the card is opened again (which asks for it again); a start at 0, or at the
    /// previous episode's offset, would write over the saved position.
    func testTryAgainAsksForTheSavedPositionThatDidNotArrive() {
        // The item arrived, its progress request failed; nothing was ever requested.
        XCTAssertEqual(
            PlaybackRetry.plan(resolvedItemId: 19, cardId: 19, startResolved: false, playerPosition: nil, requestedPosition: 0),
            .reopen
        )
        // Up Next: the next episode's progress failed; the previous one started at 600 s.
        XCTAssertEqual(
            PlaybackRetry.plan(resolvedItemId: 5, cardId: 5, startResolved: false, playerPosition: nil, requestedPosition: 600),
            .reopen
        )
        // The item itself did not arrive (first open, or a failed episode switch).
        XCTAssertEqual(
            PlaybackRetry.plan(resolvedItemId: nil, cardId: 19, startResolved: false, playerPosition: nil, requestedPosition: 0),
            .reopen
        )
        XCTAssertEqual(
            PlaybackRetry.plan(resolvedItemId: 4, cardId: 5, startResolved: true, playerPosition: nil, requestedPosition: 600),
            .reopen
        )
        // A session was begun: the player's position, else where it was asked to start
        // (the item is torn down behind the error screen).
        XCTAssertEqual(
            PlaybackRetry.plan(resolvedItemId: 19, cardId: 19, startResolved: true, playerPosition: 100, requestedPosition: 45),
            .restart(at: 100)
        )
        XCTAssertEqual(
            PlaybackRetry.plan(resolvedItemId: 19, cardId: 19, startResolved: true, playerPosition: nil, requestedPosition: 45),
            .restart(at: 45)
        )
    }

    func testErrorMapping() async {
        let transport = MockTransport { request in
            switch request.url?.path {
            case "/api/me": return .json(#"{"error":"Sign in required"}"#, status: 401)
            case "/api/play/1": return .json(#"{"error":"This profile is already watching on another device"}"#, status: 429)
            case "/api/subs/1/3.vtt": return .json(#"{"error":"Video is still being prepared"}"#, status: 503, headers: ["Retry-After": "2"])
            default: return .json("404 page not found", status: 404)
            }
        }
        let client = APIClient(baseURL: base, token: "t", transport: transport)

        do {
            _ = try await client.me()
            XCTFail("expected 401")
        } catch {
            XCTAssertEqual(error as? APIError, .unauthorized(message: "Sign in required"))
        }

        do {
            _ = try await client.play(fileId: 1, PlayRequest(caps: .appleTV()))
            XCTFail("expected 429")
        } catch let error as APIError {
            XCTAssertTrue(error.isTooManySessions)
            XCTAssertEqual(error.serverMessage, "This profile is already watching on another device")
        } catch {
            XCTFail("\(error)")
        }

        do {
            _ = try await client.data(path: "/api/subs/1/3.vtt")
            XCTFail("expected 503")
        } catch {
            XCTAssertEqual(error as? APIError, .server(status: 503, message: "Video is still being prepared", code: nil, retryAfter: 2))
        }

        do {
            _ = try await client.item(id: 999)
            XCTFail("expected 404")
        } catch let error as APIError {
            XCTAssertTrue(error.isNotFound)
            XCTAssertNil(error.serverMessage, "plain text is not the server's message")
        } catch {
            XCTFail("\(error)")
        }
    }

    /// A proxy's error page while the server is away: its markup is not an error text.
    func testAProxysErrorPageIsNotTheMessage() async {
        let page = "<html>\r\n<head><title>502 Bad Gateway</title></head></html>"
        for status in [401, 502] {
            let client = APIClient(baseURL: base, token: "t", transport: MockTransport { _ in .json(page, status: status) })
            do {
                _ = try await client.me()
                XCTFail("expected \(status)")
            } catch {
                XCTAssertEqual((error as? APIError)?.statusCode, status)
                XCTAssertNil((error as? APIError)?.serverMessage, "\(status)")
            }
        }
    }

    /// A track the server is still extracting: nothing yet (503), then the cues so far (marked
    /// partial), then the whole track. One ask is one answer; the 503 is waited out.
    func testSubtitlePartsComeAsTheServerHasThem() async throws {
        let vtt = { (text: String) in "WEBVTT\n\n00:00.000 --> 00:05.000\n\(text)\n" }
        let answers = Locked<[MockTransport.Reply]>([
            .json(#"{"error":"Subtitles are being prepared"}"#, status: 503, headers: ["Retry-After": "0.5"]),
            .json(vtt("part"), headers: ["X-Vault-Partial": "1", "Retry-After": "1"]),
            .json(vtt("whole")),
        ])
        let transport = MockTransport { _ in answers.withLock { $0.isEmpty ? .json(vtt("whole")) : $0.removeFirst() } }
        let client = APIClient(baseURL: base, token: "t", transport: transport)

        let first = try await client.subtitlePart(path: "/api/subs/5/6.vtt")
        XCTAssertEqual(first, SubtitlePart(text: vtt("part"), partial: true, retryAfter: 1))
        let second = try await client.subtitlePart(path: "/api/subs/5/6.vtt")
        XCTAssertEqual(second, SubtitlePart(text: vtt("whole"), partial: false, retryAfter: 5))
        XCTAssertEqual(transport.requests.count, 3)

        // the one-answer download (the addon ways' tracks): no asking again for the rest
        answers.withLock { $0 = [.json(vtt("part"), headers: ["X-Vault-Partial": "1", "Retry-After": "1"])] }
        let cues = try await client.subtitleCues(path: "/api/subs/5/6.vtt")
        XCTAssertEqual(cues.map(\.text), ["part"])
        XCTAssertEqual(transport.requests.count, 4)
    }

    /// Past the attempts the 503 is the answer (the caller says the subtitles could not be loaded).
    func testSubtitlePartGivesUpAfterTheAttempts() async {
        let transport = MockTransport { _ in .json(#"{"error":"busy"}"#, status: 503, headers: ["Retry-After": "0.5"]) }
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        do {
            _ = try await client.subtitlePart(path: "/api/subs/5/6.vtt", attempts: 3)
            XCTFail("expected 503")
        } catch {
            XCTAssertEqual(error as? APIError, .server(status: 503, message: "busy", code: nil, retryAfter: 0.5))
        }
        XCTAssertEqual(transport.requests.count, 3)
    }

    private func follow(_ steps: [SubtitleStep], fallback: SubtitleStep = .fail(.timedOut)) async throws -> (parts: [String], pauses: [Double], asked: Int) {
        let transport = SubtitleTransport(steps, fallback: fallback)
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        let parts = Locked<[String]>([])
        let pauses = Locked<[Double]>([])
        try await client.followSubtitle(
            path: "/api/subs/5/6.vtt",
            pause: { seconds in pauses.withLock { $0.append(seconds) } },
            onPart: { part in
                parts.withLock { $0.append(part.text) }
                return true
            }
        )
        return (parts.current, pauses.current, transport.asked)
    }

    /// The parts are asked for until the track is whole, each after the server's Retry-After.
    func testFollowSubtitleAsksUntilWhole() async throws {
        let r = try await follow([.part("a", 1), .part("b", 0.5), .whole("c")])
        XCTAssertEqual(r.parts, [SubtitleStep.vtt("a"), SubtitleStep.vtt("b"), SubtitleStep.vtt("c")])
        XCTAssertEqual(r.pauses, [1, 0.5])
        XCTAssertEqual(r.asked, 3)
    }

    /// A failed ask after the first part keeps what was shown, and is asked again after a growing pause.
    func testFollowSubtitleKeepsAskingAfterAFailedAsk() async throws {
        let r = try await follow([.part("a", 1), .fail(.timedOut), .status(502), .part("b", 1), .whole("c")])
        XCTAssertEqual(r.parts, [SubtitleStep.vtt("a"), SubtitleStep.vtt("b"), SubtitleStep.vtt("c")])
        XCTAssertEqual(r.pauses, [1, 3, 6, 1])
    }

    /// Six failed asks in a row end the following without an error: the cues shown stay.
    func testFollowSubtitleGivesUpAfterTheFailures() async throws {
        let r = try await follow([.part("a", 1)], fallback: .fail(.networkConnectionLost))
        XCTAssertEqual(r.parts, [SubtitleStep.vtt("a")])
        XCTAssertEqual(r.asked, 1 + APIClient.subtitleMaxFailures)
        XCTAssertEqual(r.pauses, [1, 3, 6, 12, 24, 30])
    }

    /// Good answers start the count again.
    func testFollowSubtitleCountsFailuresInARow() async throws {
        var steps: [SubtitleStep] = [.part("a", 1)]
        steps += Array(repeating: .fail(.timedOut), count: APIClient.subtitleMaxFailures - 1)
        steps += [.part("b", 1)]
        steps += Array(repeating: .fail(.timedOut), count: APIClient.subtitleMaxFailures - 1)
        steps += [.whole("c")]
        let r = try await follow(steps)
        XCTAssertEqual(r.parts.last, SubtitleStep.vtt("c"))
    }

    /// A missing or forbidden track is not asked for again.
    func testFollowSubtitleStopsOnAMissingTrack() async throws {
        for status in [401, 403, 404, 410] {
            let r = try await follow([.part("a", 1), .status(status), .whole("never")])
            XCTAssertEqual(r.parts, [SubtitleStep.vtt("a")], "\(status)")
            XCTAssertEqual(r.asked, 2, "\(status)")
        }
        do {
            _ = try await follow([.status(404)])
            XCTFail("expected 404")
        } catch {
            XCTAssertEqual((error as? APIError)?.statusCode, 404)
        }
    }

    /// Nothing shown yet and the asks keep failing: the error comes out (the player says so).
    func testFollowSubtitleThrowsWhenNothingWasShown() async {
        do {
            _ = try await follow([], fallback: .fail(.timedOut))
            XCTFail("expected a transport error")
        } catch {
            guard case .transport = error as? APIError else { return XCTFail("\(error)") }
        }
    }

    /// The player is stopped while the next ask waits: the task ends and asks no more.
    func testFollowSubtitleEndsWhenItsTaskIsCancelled() async {
        let transport = SubtitleTransport([.part("a", 30)], fallback: .part("never", 30))
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        let shown = Locked<Int>(0)
        let task = Task {
            try await client.followSubtitle(path: "/api/subs/5/6.vtt", onPart: { _ in
                shown.withLock { $0 += 1 }
                return true
            })
        }
        while shown.current == 0 { try? await Task.sleep(nanoseconds: 10_000_000) }
        task.cancel()
        let started = Date()
        let result = await task.result
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        if case .success = result { XCTFail("the cancelled task should end with CancellationError") }
        XCTAssertEqual(transport.asked, 1)
    }

    /// onPart returning false (the model is gone) ends it.
    func testFollowSubtitleStopsWhenTheCallerIsGone() async throws {
        let transport = SubtitleTransport([.part("a", 1)], fallback: .part("b", 1))
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        try await client.followSubtitle(path: "/api/subs/5/6.vtt", pause: { _ in }, onPart: { _ in false })
        XCTAssertEqual(transport.asked, 1)
    }

    /// The following says it asks again for partial answers (the server may answer at once with the
    /// cues so far); the one-answer download (the addon ways' tracks) does not, and is held until whole.
    func testSubtitleRequestsSayWhetherTheyAskAgain() async throws {
        let transport = MockTransport { _ in .json("WEBVTT\n\n00:00.000 --> 00:05.000\na\n") }
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        try await client.followSubtitle(path: "/api/subs/5/6.vtt", pause: { _ in }, onPart: { _ in true })
        _ = try await client.subtitleCues(path: "/api/subs/5/6.vtt")
        let caps = transport.requests.map { $0.value(forHTTPHeaderField: "X-Vault-Caps") }
        XCTAssertEqual(caps, ["external-audio,subs-partial", "external-audio"])
    }

    func testLyricsNotFoundIsNil() async throws {
        let transport = MockTransport { _ in .json(#"{"error":"No lyrics"}"#, status: 404) }
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        let lyrics = try await client.lyrics(trackId: 16)
        XCTAssertNil(lyrics)
    }

    func testQueryParameters() async throws {
        let transport = MockTransport { request in
            if request.url?.path == "/api/music/shuffle" { return .json(#"{"tracks":[]}"#) }
            return .json(#"{"items":[],"total":0}"#)
        }
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        _ = try await client.items(kind: .movie, sort: .title, offset: 120)
        _ = try await client.albums(sort: .year, genre: "Rock", artistId: 13, starred: true)
        _ = try await client.shuffle(.genre("Hip Hop"))
        XCTAssertEqual(transport.requests.map(\.pathAndQuery), [
            "/api/items?kind=movie&sort=title&limit=120&offset=120",
            "/api/music/albums?sort=year&genre=Rock&artist=13&starred=1&limit=120",
            "/api/music/shuffle?source=genre&genre=Hip%20Hop",
        ])
    }

    func testMediaKeyStoreCachesUntilNearExpiry() async throws {
        let clock = Locked(Date(timeIntervalSince1970: 1_800_000_000))
        let transport = MockTransport { _ in
            let expiry = Timestamp.format(clock.current.addingTimeInterval(12 * 3600))
            return .json(#"{"key":"k-\#(replyCounter.next())","expiresAt":"\#(expiry)"}"#)
        }
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        let store = MediaKeyStore(client: client, now: { clock.current })
        let first = try await store.key()
        let second = try await store.key()
        XCTAssertEqual(first, second)
        XCTAssertEqual(transport.requests.count, 1)

        clock.withLock { $0.addTimeInterval(11.5 * 3600) }
        let third = try await store.key()
        XCTAssertNotEqual(third, first)
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertEqual(transport.requests[0].httpMethod, "POST")
    }

    func testPlaybackProgressReporter() async throws {
        let transport = MockTransport { _ in .noContent }
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        let reporter = PlaybackProgressReporter(client: client, itemId: 19)

        await reporter.reportIfMoved()
        XCTAssertTrue(transport.requests.isEmpty, "nothing recorded yet")

        await reporter.update(positionMs: 10_000, durationMs: 60_046)
        await reporter.reportIfMoved()
        XCTAssertEqual(transport.requests.count, 1)

        await reporter.update(positionMs: 10_300, durationMs: 60_046)
        await reporter.reportIfMoved()
        XCTAssertEqual(transport.requests.count, 1, "moved less than 0.5 s")

        await reporter.flush()
        XCTAssertEqual(transport.requests.count, 2, "flush writes any change")
        await reporter.flush()
        XCTAssertEqual(transport.requests.count, 2, "no change, no write")

        let last = try XCTUnwrap(transport.requests.last)
        XCTAssertEqual(last.httpMethod, "PUT")
        XCTAssertEqual(last.pathAndQuery, "/api/progress/19")
        XCTAssertEqual(last.bodyJSON?["positionMs"] as? Int, 10_300)
        XCTAssertEqual(last.bodyJSON?["durationMs"] as? Int, 60_046)
        XCTAssertNil(last.bodyJSON?["locator"])
    }

    func testVideoSessionReplacesAndStops() async throws {
        let sessions = Locked(0)
        let transport = MockTransport { request in
            switch (request.httpMethod ?? "", request.url?.path ?? "") {
            case ("POST", "/api/auth/media-key"):
                return .json(#"{"key":"mk1","expiresAt":"2099-01-01T00:00:00Z"}"#)
            case ("POST", "/api/play/12"):
                let n = sessions.withLock { value -> Int in value += 1; return value }
                let start = (request.bodyJSON?["startSec"] as? Double) ?? 0
                return .json(#"{"mode":"remux","url":"/api/hls/s\#(n)/index.m3u8","reason":"","startSec":\#(start),"durationMs":60046,"audioIndex":1,"audio":[],"subtitles":[],"quality":{"selected":"auto","applied":"original","remote":false},"hlsComplete":true}"#)
            default:
                return .noContent
            }
        }
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        let session = VideoPlaybackSession(client: client, mediaKeys: MediaKeyStore(client: client), fileId: 12, keepAliveInterval: 3600)

        let first = try await session.start(at: 0)
        XCTAssertEqual(first.url.absoluteString, "http://tv.test:8420/api/hls/s1/index.m3u8?mk=mk1")
        let firstPlay = try XCTUnwrap(transport.requests.first { $0.url?.path == "/api/play/12" })
        let caps = try XCTUnwrap(firstPlay.bodyJSON?["caps"] as? [String: Any])
        XCTAssertEqual(caps["hevcNeedsHvc1"] as? Bool, true)
        XCTAssertNil(firstPlay.bodyJSON?["replaceSession"])

        // A complete playlist is requested from the start; the player seeks to 30 s itself.
        let second = try await session.start(at: 30, options: PlaybackOptions(audioIndex: 2))
        XCTAssertEqual(second.hlsSessionID, "s2")
        XCTAssertEqual(second.timelineOffset, 0)
        XCTAssertEqual(second.initialPlayerSeek, 30)
        let secondPlay = try XCTUnwrap(transport.requests.last { $0.url?.path == "/api/play/12" })
        XCTAssertEqual(secondPlay.bodyJSON?["replaceSession"] as? String, "s1")
        XCTAssertEqual(secondPlay.bodyJSON?["audioIndex"] as? Int, 2)
        XCTAssertEqual(secondPlay.bodyJSON?["startSec"] as? Double, 0)

        await session.stop()
        let last = try XCTUnwrap(transport.requests.last)
        XCTAssertEqual(last.httpMethod, "DELETE")
        XCTAssertEqual(last.url?.path, "/api/hls/s2")
        let current = await session.current
        XCTAssertNil(current)
    }

    func testVideoSessionStartsGrowingPlaylistAtPosition() async throws {
        let sessions = Locked(0)
        let transport = MockTransport { request in
            switch (request.httpMethod ?? "", request.url?.path ?? "") {
            case ("POST", "/api/auth/media-key"):
                return .json(#"{"key":"mk1","expiresAt":"2099-01-01T00:00:00Z"}"#)
            case ("POST", "/api/play/7"):
                let n = sessions.withLock { value -> Int in value += 1; return value }
                let start = (request.bodyJSON?["startSec"] as? Double) ?? 0
                return .json(#"{"mode":"transcode","url":"/api/hls/e\#(n)/index.m3u8","startSec":\#(max(0, start - 2)),"durationMs":60000}"#)
            default:
                return .noContent
            }
        }
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        let session = VideoPlaybackSession(client: client, mediaKeys: MediaKeyStore(client: client), fileId: 7, keepAliveInterval: 3600)

        let source = try await session.start(at: 40)
        let plays = transport.requests.filter { $0.url?.path == "/api/play/7" }
        XCTAssertEqual(plays.count, 2)
        XCTAssertEqual(plays[1].bodyJSON?["startSec"] as? Double, 40)
        XCTAssertEqual(plays[1].bodyJSON?["replaceSession"] as? String, "e1")
        XCTAssertEqual(source.hlsSessionID, "e2")
        XCTAssertEqual(source.timelineOffset, 38)
        XCTAssertEqual(source.initialPlayerSeek, 2)
        await session.stop()
    }

    func testKeepAliveExpiry() async throws {
        let expired = expectation(description: "expired")
        let transport = MockTransport { request in
            switch (request.httpMethod ?? "", request.url?.path ?? "") {
            case ("POST", "/api/auth/media-key"):
                return .json(#"{"key":"mk","expiresAt":"2099-01-01T00:00:00Z"}"#)
            case ("POST", "/api/play/5"):
                return .json(#"{"mode":"transcode","url":"/api/hls/gone/index.m3u8","startSec":0,"durationMs":1000}"#)
            case ("PUT", "/api/hls/gone"):
                return .json(#"{"error":"Session not found"}"#, status: 404)
            default:
                return .noContent
            }
        }
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        let session = VideoPlaybackSession(client: client, mediaKeys: MediaKeyStore(client: client), fileId: 5, keepAliveInterval: 0.05)
        await session.onEnded { reason in
            XCTAssertEqual(reason, .expired)
            expired.fulfill()
        }
        try await session.start(at: 0)
        await fulfillment(of: [expired], timeout: 5)
        let current = await session.current
        XCTAssertNil(current)
    }

    func testKeepAliveUnauthorizedEndsSession() async throws {
        let ended = expectation(description: "unauthorized")
        let transport = MockTransport { request in
            switch (request.httpMethod ?? "", request.url?.path ?? "") {
            case ("POST", "/api/auth/media-key"):
                return .json(#"{"key":"mk","expiresAt":"2099-01-01T00:00:00Z"}"#)
            case ("POST", "/api/play/5"):
                return .json(#"{"mode":"transcode","url":"/api/hls/s/index.m3u8","startSec":0,"durationMs":1000}"#)
            case ("PUT", "/api/hls/s"):
                return .json(#"{"error":"Sign in required"}"#, status: 401)
            default:
                return .noContent
            }
        }
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        let session = VideoPlaybackSession(client: client, mediaKeys: MediaKeyStore(client: client), fileId: 5, keepAliveInterval: 0.05)
        await session.onEnded { reason in
            XCTAssertEqual(reason, .unauthorized)
            ended.fulfill()
        }
        try await session.start(at: 0)
        await fulfillment(of: [ended], timeout: 5)
        try await Task.sleep(nanoseconds: 200_000_000)
        let pings = transport.requests.filter { $0.httpMethod == "PUT" }.count
        XCTAssertEqual(pings, 1, "keepalive stops after a 401")
    }

    func testStopDuringStartDeletesTheNewSession() async throws {
        let gate = Locked<CheckedContinuation<Void, Never>?>(nil)
        let playStarted = expectation(description: "play requested")
        let transport = MockTransport { request in
            switch (request.httpMethod ?? "", request.url?.path ?? "") {
            case ("POST", "/api/auth/media-key"):
                return .json(#"{"key":"mk","expiresAt":"2099-01-01T00:00:00Z"}"#)
            case ("POST", "/api/play/9"):
                return .json(#"{"mode":"remux","url":"/api/hls/late/index.m3u8","startSec":0,"durationMs":1000,"hlsComplete":true}"#)
            default:
                return .noContent
            }
        }
        transport.beforeReply = { request in
            guard request.url?.path == "/api/play/9" else { return }
            playStarted.fulfill()
            await withCheckedContinuation { continuation in gate.withLock { $0 = continuation } }
        }
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        let session = VideoPlaybackSession(client: client, mediaKeys: MediaKeyStore(client: client), fileId: 9, keepAliveInterval: 3600)
        let start = Task { try await session.start(at: 0) }
        await fulfillment(of: [playStarted], timeout: 5)
        await session.stop()
        gate.withLock { $0?.resume() }
        do {
            _ = try await start.value
            XCTFail("start should give up after stop")
        } catch is CancellationError {}
        let deleted = transport.requests.contains { $0.httpMethod == "DELETE" && $0.url?.path == "/api/hls/late" }
        XCTAssertTrue(deleted)
        let current = await session.current
        XCTAssertNil(current)
    }
}

/// Monotonic counter for mock replies.
let replyCounter = Counter()

final class Counter: @unchecked Sendable {
    private let value = Locked(0)

    func next() -> Int {
        value.withLock { current -> Int in current += 1; return current }
    }
}

/// One scripted answer of `SubtitleTransport`.
enum SubtitleStep {
    case part(String, Double)
    case whole(String)
    case status(Int)
    case fail(URLError.Code)

    static func vtt(_ text: String) -> String { "WEBVTT\n\n00:00.000 --> 00:05.000\n\(text)\n" }
}

/// Answers a subtitle path with scripted steps (then `fallback`), counting the asks.
final class SubtitleTransport: HTTPTransport, @unchecked Sendable {
    private let steps: Locked<[SubtitleStep]>
    private let fallback: SubtitleStep
    private let count = Locked<Int>(0)

    init(_ steps: [SubtitleStep], fallback: SubtitleStep) {
        self.steps = Locked(steps)
        self.fallback = fallback
    }

    var asked: Int { count.current }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        count.withLock { $0 += 1 }
        let step = steps.withLock { $0.isEmpty ? fallback : $0.removeFirst() }
        var status = 200
        var headers: [String: String] = [:]
        var body = ""
        switch step {
        case .part(let text, let retryAfter):
            body = SubtitleStep.vtt(text)
            headers = ["X-Vault-Partial": "1", "Retry-After": "\(retryAfter)"]
        case .whole(let text):
            body = SubtitleStep.vtt(text)
        case .status(let code):
            status = code
            body = #"{"error":"no"}"#
        case .fail(let code):
            throw URLError(code)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        return (Data(body.utf8), response)
    }
}

// MARK: TV sign-in: «Вход на ТВ», a Family's members, a member's password

extension ClientTests {
    /// A transport that cannot reach the server.
    final class UnreachableTransport: HTTPTransport, @unchecked Sendable {
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            throw APIError.transport("offline")
        }
    }

    func testTVSignInMode() async throws {
        let on = MockTransport { _ in .json(#"{"tvRememberProfiles":true}"#) }
        let remember = await APIClient(baseURL: base, transport: on).tvSignInMode(fallback: .ask)
        XCTAssertEqual(remember, .remember)
        let request = try XCTUnwrap(on.requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.pathAndQuery, "/api/auth/tv-signin")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))

        let off = MockTransport { _ in .json(#"{"tvRememberProfiles":false}"#) }
        let ask = await APIClient(baseURL: base, transport: off).tvSignInMode(fallback: .remember)
        XCTAssertEqual(ask, .ask)

        let old = MockTransport { _ in .json(#"{"error":"not found"}"#, status: 404) }
        let legacy = await APIClient(baseURL: base, transport: old).tvSignInMode(fallback: .remember)
        XCTAssertEqual(legacy, .legacy, "only a 404 proves an old core")
    }

    /// Review Focus 7: the request failed: the mode this server named last.
    func testTVSignInModeFailureKeepsTheLastNamedMode() async {
        let offline = await APIClient(baseURL: base, transport: UnreachableTransport()).tvSignInMode(fallback: .remember)
        XCTAssertEqual(offline, .remember)
        let broken = MockTransport { _ in .json(#"{"error":"busy"}"#, status: 500) }
        let failed = await APIClient(baseURL: base, transport: broken).tvSignInMode(fallback: .remember)
        XCTAssertEqual(failed, .remember)
        let garbled = MockTransport { _ in .json("<html>") }
        let unreadable = await APIClient(baseURL: base, transport: garbled).tvSignInMode(fallback: .ask)
        XCTAssertEqual(unreadable, .ask)
    }

    func testFamilyMembers() async throws {
        let transport = MockTransport { _ in
            .json(#"[{"id":4,"name":"Daria","avatar":"grad-3","photo":"/api/profiles/4/photo?v=1","hasPassword":true},{"id":5,"name":"Pavel","avatar":"grad-1","hasPassword":false}]"#)
        }
        let members = try await APIClient(baseURL: base, transport: transport).familyMembers(familyId: 3)
        XCTAssertEqual(members.map(\.id), [4, 5])
        XCTAssertEqual(members[0].name, "Daria")
        XCTAssertEqual(members[0].photo, "/api/profiles/4/photo?v=1")
        XCTAssertTrue(members[0].hasPassword)
        XCTAssertEqual(members[1].photo, "")
        XCTAssertFalse(members[1].hasPassword)
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.pathAndQuery, "/api/profiles/3/members")
    }

    func testSignInWithAMembersPassword() async throws {
        let transport = MockTransport { _ in .json(#"{"token":"tok","user":{"id":3,"name":"Family","avatar":"grad-2"}}"#) }
        let client = APIClient(baseURL: base, transport: transport)
        let device = DeviceInfo(id: "tv-signin-01", name: "Living Room", model: "AppleTV14,1", version: "1.0", platform: "tvos")
        try await client.signIn(userId: 3, password: "pw", memberId: 4, device: device)
        let body = try XCTUnwrap(transport.requests.first?.bodyJSON)
        XCTAssertEqual(body["userId"] as? Int, 3)
        XCTAssertEqual(body["memberId"] as? Int, 4)
        XCTAssertEqual(body["password"] as? String, "pw")

        try await client.signIn(userId: 3, password: "pw", device: device)
        XCTAssertNil(transport.requests.last?.bodyJSON?["memberId"], "no member: the field is left out")
    }

    func testProfilesSayFamilyAndKid() throws {
        let family = try Samples.decode([Profile].self, "profiles-family.json")
        XCTAssertEqual(family.map(\.isKid), [false, true, false])
        XCTAssertEqual(family.map(\.isFamily), [false, false, true])
        let old = try Samples.decode([Profile].self, "profiles.json")
        XCTAssertEqual(old.map(\.isKid), [false, false], "an older core leaves the fields out")
        XCTAssertEqual(old.map(\.isFamily), [false, false])
    }
}
