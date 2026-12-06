import Foundation
import XCTest
@testable import AntresolKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The event stream's format: bytes to lines, lines to events, `retry:`, comments.
final class EventStreamParserTests: XCTestCase {
    /// All events of `text`, and the parser's `retry:`.
    private func parse(_ text: String) -> (events: [ServerEvent], retryMs: Int?) {
        var splitter = EventLineSplitter()
        var parser = EventStreamParser()
        var events: [ServerEvent] = []
        for line in splitter.push(Array(text.utf8)) {
            if let event = parser.feed(line) { events.append(event) }
        }
        return (events, parser.retryMs)
    }

    private func text(_ event: ServerEvent) -> String { String(decoding: event.data, as: UTF8.self) }

    func testTheServersOwnOpeningHasNoEventAndSetsTheRetryTime() throws {
        let sample = String(decoding: try Samples.data("sse-stream.txt"), as: UTF8.self)
        let (events, retry) = parse(sample)
        XCTAssertTrue(events.isEmpty, "`: connected` and `: ping` are comments")
        XCTAssertEqual(retry, 5000)
    }

    func testSendtoOfferedAndClearedWithTheirJSON() throws {
        let sample = String(decoding: try Samples.data("sse-sendto.txt"), as: UTF8.self)
        let (events, retry) = parse(sample)
        XCTAssertEqual(retry, 5000)
        XCTAssertEqual(events.map(\.type), [ServerEvent.sendtoOffered, ServerEvent.sendtoCleared])
        XCTAssertEqual(ServerEvent.sendtoOffered, "sendto.offered")
        XCTAssertEqual(ServerEvent.sendtoCleared, "sendto.cleared")
        let offered = try XCTUnwrap(events[0].decoded(SendtoEventData.self))
        XCTAssertEqual(offered, SendtoEventData(deviceKey: "tv-key-1", id: 5))
        XCTAssertEqual(events[1].decoded(SendtoEventData.self)?.id, 5)
    }

    func testAPingBetweenEventsIsSkipped() {
        let (events, _) = parse("event: a\ndata: 1\n\n: ping\n\n: ping\n\nevent: b\ndata: 2\n\n")
        XCTAssertEqual(events.map(\.type), ["a", "b"])
        XCTAssertEqual(events.map(text), ["1", "2"])
    }

    func testDataLinesAreJoinedWithANewline() {
        let (events, _) = parse("event: x\ndata: first\ndata: second\ndata:\ndata: last\n\n")
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(text(events[0]), "first\nsecond\n\nlast")
    }

    func testOneSpaceAfterTheColonIsDroppedAndNoSpaceIsFine() {
        let (events, _) = parse("event:a\ndata:{\"id\":1}\n\nevent:  b\ndata:  two spaces\n\n")
        XCTAssertEqual(events.map(\.type), ["a", " b"])
        XCTAssertEqual(events.map(text), ["{\"id\":1}", " two spaces"])
    }

    func testAnEventWithoutANameIsAMessageAndTheNameDoesNotCarryOver() {
        let (events, _) = parse("event: named\ndata: 1\n\ndata: 2\n\n")
        XCTAssertEqual(events.map(\.type), ["named", "message"])
    }

    func testABlankLineWithoutDataEndsNothingAndDropsTheName() {
        let (events, _) = parse("event: lonely\n\ndata: 1\n\n")
        XCTAssertEqual(events.map(\.type), ["message"], "the name of an event that had no data is not used for the next one")
        XCTAssertEqual(events.map(text), ["1"])
    }

    func testAnEventWaitsForItsBlankLine() {
        var parser = EventStreamParser()
        XCTAssertNil(parser.feed("event: a"))
        XCTAssertNil(parser.feed("data: 1"))
        XCTAssertEqual(parser.feed("")?.type, "a")
        XCTAssertNil(parser.feed(""), "a second blank line ends nothing")
    }

    func testOtherFieldsAreIgnored() {
        let (events, _) = parse("id: 7\nunknown: x\nevent: a\ndata: 1\n\n")
        XCTAssertEqual(events.map(\.type), ["a"])
        XCTAssertEqual(events.map(text), ["1"])
    }

    func testRetryKeepsTheLastValidValue() {
        XCTAssertEqual(parse("retry: 5000\n").retryMs, 5000)
        XCTAssertEqual(parse("retry: 5000\nretry: 2000\n").retryMs, 2000)
        for bad in ["retry: abc\n", "retry: -5\n", "retry: 5 000\n", "retry: 1.5\n", "retry:\n", "retry\n"] {
            XCTAssertEqual(parse("retry: 3000\n" + bad).retryMs, 3000, "\(bad) leaves the time as it was")
        }
        XCTAssertNil(parse(": retry: 5000\n").retryMs, "a comment is not a field")
    }

    func testTheSplitterKnowsEveryLineEnd() {
        var splitter = EventLineSplitter()
        XCTAssertEqual(splitter.push(Array("a\nb\r\nc\rd\r\n\r\ne\n\n".utf8)), ["a", "b", "c", "d", "", "e", ""])
    }

    func testTheSplitterKeepsBlankLinesAndWaitsForTheEndOfALine() {
        var splitter = EventLineSplitter()
        XCTAssertEqual(splitter.push(Array("data: 1\n\n".utf8)), ["data: 1", ""])
        XCTAssertEqual(splitter.push(Array("data: unfin".utf8)), [])
        XCTAssertEqual(splitter.push(Array("ished\n".utf8)), ["data: unfinished"])
    }

    func testACarriageReturnAndItsLineFeedMayArriveInSeparateReads() {
        var splitter = EventLineSplitter()
        XCTAssertEqual(splitter.push(Array("a\r".utf8)), ["a"])
        XCTAssertEqual(splitter.push(Array("\nb\n".utf8)), ["b"], "the line feed after `\\r` is the same line end")
    }

    func testAnEventSplitByteByByteComesOutWhole() throws {
        let sample = String(decoding: try Samples.data("sse-sendto.txt"), as: UTF8.self)
        var splitter = EventLineSplitter()
        var parser = EventStreamParser()
        var events: [ServerEvent] = []
        for byte in sample.utf8 {
            if let line = splitter.push(byte), let event = parser.feed(line) { events.append(event) }
        }
        XCTAssertEqual(events.map(\.type), parse(sample).events.map(\.type))
        XCTAssertEqual(events.count, 2)
    }

    func testMultiByteTextSplitInTheMiddleOfACharacterIsRead() {
        let (events, _) = parse("event: t\ndata: {\"title\":\"Дом у дороги\"}\n\n")
        XCTAssertEqual(text(events[0]), "{\"title\":\"Дом у дороги\"}")
    }

    func testDataThatIsNotTheExpectedJSONDecodesToNil() {
        let event = ServerEvent(type: "sendto.offered", data: Data("not json".utf8))
        XCTAssertNil(event.decoded(SendtoEventData.self))
    }
}

/// How long the stream waits before it connects again.
final class ReconnectTests: XCTestCase {
    private func seconds(_ delay: Duration) -> Double {
        Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18
    }

    func testTheWaitsDoubleFromOneSecondUpToAMinute() {
        let waits = (0..<8).map { seconds(Reconnect.delay(attempt: $0, retryMs: nil)) }
        XCTAssertEqual(waits, [1, 2, 4, 8, 16, 32, 60, 60])
    }

    func testTheStreamsOwnRetryIsTheFirstWait() {
        let waits = (0..<6).map { seconds(Reconnect.delay(attempt: $0, retryMs: 5000)) }
        XCTAssertEqual(waits, [5, 10, 20, 40, 60, 60])
    }

    func testARetryOfZeroOrLessIsNotUsedAndAHugeOneIsCapped() {
        XCTAssertEqual(seconds(Reconnect.delay(attempt: 0, retryMs: 0)), 1)
        XCTAssertEqual(seconds(Reconnect.delay(attempt: 1, retryMs: -10)), 2)
        XCTAssertEqual(seconds(Reconnect.delay(attempt: 0, retryMs: 600_000)), 60)
        XCTAssertEqual(seconds(Reconnect.delay(attempt: 0, retryMs: Int.max / 4)), 60)
    }

    func testNoCountIsTooBigAndNoneIsTooSmall() {
        XCTAssertEqual(seconds(Reconnect.delay(attempt: 1_000_000, retryMs: nil)), 60)
        XCTAssertEqual(seconds(Reconnect.delay(attempt: -3, retryMs: nil)), 1)
    }
}

/// A scripted server for `EventStreamLoop`: the steps are the connections it makes, in order. After the
/// last one a connection waits until the loop is stopped (so a test reads what happened up to there).
final class StreamScript: @unchecked Sendable {
    enum Step {
        case fail(Error)
        /// The server answers and writes `text`, then ends the stream (or breaks it with `error`).
        case stream(String, error: Error? = nil)
    }

    private struct State {
        var steps: [Step]
        var opened = 0
        var held = false
        var waits: [Duration] = []
        var closed = 0
    }

    private let state: Locked<State>

    init(_ steps: [Step]) {
        state = Locked(State(steps: steps))
    }

    var opened: Int { state.current.opened }
    var held: Bool { state.current.held }
    var waits: [Duration] { state.current.waits }
    var seconds: [Double] { waits.map { Double($0.components.seconds) + Double($0.components.attoseconds) / 1e18 } }

    func open() async throws -> AsyncThrowingStream<UInt8, Error> {
        let step = state.withLock { s -> Step? in
            s.opened += 1
            if s.steps.isEmpty {
                s.held = true
                return nil
            }
            return s.steps.removeFirst()
        }
        switch step {
        case nil:
            try await Task.sleep(for: .seconds(3600))
            throw CancellationError()
        case .fail(let error):
            throw error
        case .stream(let text, let error):
            return AsyncThrowingStream { continuation in
                for byte in text.utf8 { continuation.yield(byte) }
                continuation.finish(throwing: error)
            }
        }
    }

    /// A `sleep` for the loop that does not wait but remembers how long it was asked to.
    func sleep(_ duration: Duration) async throws {
        state.withLock { $0.waits.append(duration) }
        try Task.checkCancellation()
        await Task.yield()
    }

    func waitUntilHeld(timeout: TimeInterval = 5) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !held {
            guard Date() < deadline else {
                XCTFail("the loop did not reach the end of the script (opened \(opened) times, waits \(seconds))")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// The reconnecting loop, on a scripted transport and with no real waiting.
final class EventStreamLoopTests: XCTestCase {
    private let offered = "event: sendto.offered\ndata: {\"deviceKey\":\"k\",\"id\":%d}\n\n"
    private func offer(_ id: Int) -> String { String(format: offered, id) }
    private let lost = URLError(.networkConnectionLost)
    private let unreachable = URLError(.notConnectedToInternet)

    private func run(
        _ script: StreamScript,
        onConnected: @escaping @Sendable () -> Void = {},
        onUnauthorized: @escaping @Sendable () -> Void = {}
    ) -> (events: Locked<[ServerEvent]>, task: Task<Void, Never>) {
        let loop = EventStreamLoop(open: { try await script.open() }, sleep: { try await script.sleep($0) },
                                   onConnected: onConnected, onUnauthorized: onUnauthorized)
        let received = Locked<[ServerEvent]>([])
        let task = Task {
            for await event in loop.events() { received.withLock { $0.append(event) } }
        }
        return (received, task)
    }

    func testEventsComeThroughAndTheStreamIsConnectedAgainAfterItEnds() async throws {
        let script = StreamScript([.stream("retry: 5000\n: connected\n\n" + offer(1)), .stream(offer(2))])
        let (received, task) = run(script)
        try await script.waitUntilHeld()
        task.cancel()
        await task.value
        XCTAssertEqual(received.current.compactMap { $0.decoded(SendtoEventData.self)?.id }, [1, 2])
        XCTAssertEqual(script.seconds, [5, 5], "the server's own `retry:` is the wait, and it is kept for the next connection")
    }

    func testNetworkLostForTenMinutesBacksOffToAMinuteAndStartsOverAfterAConnection() async throws {
        // Review focus 4: connected, then 14 failed attempts (the network is gone), then it is back, then lost again.
        let failures = Array(repeating: StreamScript.Step.fail(unreachable), count: 14)
        let script = StreamScript([.stream("retry: 5000\n" + offer(1), error: lost)] + failures + [.stream(offer(2)), .fail(unreachable)])
        let (received, task) = run(script)
        try await script.waitUntilHeld()
        task.cancel()
        await task.value
        let waits = script.seconds
        // after the first stream: 5 s, then 10, 20, 40, 60 and 60 (nothing is asked for more often than once a minute)
        XCTAssertEqual(Array(waits.prefix(15)), [5, 10, 20, 40, 60, 60, 60, 60, 60, 60, 60, 60, 60, 60, 60])
        XCTAssertGreaterThan(waits.prefix(15).reduce(0, +), 600, "ten minutes pass with a few attempts only")
        // the connection that was made after the outage starts the count again: 5 s, 10 s
        XCTAssertEqual(Array(waits.suffix(2)), [5, 10])
        XCTAssertEqual(received.current.compactMap { $0.decoded(SendtoEventData.self)?.id }, [1, 2])
    }

    func testWithoutARetryTheWaitsStartAtOneSecondAndTheCountResetsAfterAConnection() async throws {
        let script = StreamScript([.fail(unreachable), .fail(unreachable), .fail(unreachable), .stream(""), .fail(unreachable)])
        let (_, task) = run(script)
        try await script.waitUntilHeld()
        task.cancel()
        await task.value
        XCTAssertEqual(script.seconds, [1, 2, 4, 1, 2])
    }

    func testOnConnectedRunsForEveryConnectionThatWasMade() async throws {
        let connected = Locked(0)
        let script = StreamScript([.fail(unreachable), .stream(offer(1)), .fail(unreachable), .stream(offer(2), error: lost)])
        let (_, task) = run(script, onConnected: { connected.withLock { $0 += 1 } })
        try await script.waitUntilHeld()
        task.cancel()
        await task.value
        XCTAssertEqual(connected.current, 2, "a failed attempt is not a connection")
    }

    func testAnUnauthorizedAnswerIsReportedAndEndsTheStream() async throws {
        let reported = Locked(0)
        let finished = Locked(false)
        let script = StreamScript([.fail(EventStreamFailure.unauthorized), .stream(offer(3))])
        let loop = EventStreamLoop(open: { try await script.open() }, sleep: { try await script.sleep($0) },
                                   onUnauthorized: { reported.withLock { $0 += 1 } })
        let task = Task {
            for await _ in loop.events() {}
            finished.withLock { $0 = true }
        }
        let deadline = Date().addingTimeInterval(5)
        while !finished.current, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(finished.current, "the stream ends by itself after a 401")
        task.cancel()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(reported.current, 1)
        XCTAssertEqual(script.opened, 1, "the refused token is not sent again")
        XCTAssertEqual(script.waits, [], "and nothing is waited for")
    }

    func testAnUnauthorizedAnswerAfterAConnectionEndsTheStreamToo() async throws {
        let reported = Locked(0)
        let finished = Locked(false)
        let script = StreamScript([.stream(offer(1)), .fail(EventStreamFailure.unauthorized), .stream(offer(2))])
        let received = Locked<[ServerEvent]>([])
        let loop = EventStreamLoop(open: { try await script.open() }, sleep: { try await script.sleep($0) },
                                   onUnauthorized: { reported.withLock { $0 += 1 } })
        let task = Task {
            for await event in loop.events() { received.withLock { $0.append(event) } }
            finished.withLock { $0 = true }
        }
        let deadline = Date().addingTimeInterval(5)
        while !finished.current, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(finished.current)
        task.cancel()
        XCTAssertEqual(reported.current, 1)
        XCTAssertEqual(script.opened, 2)
        XCTAssertEqual(received.current.compactMap { $0.decoded(SendtoEventData.self)?.id }, [1], "what came before the 401 was delivered")
    }

    func testANewStreamCanBeStartedAfterA401() async throws {
        // the owner starts a new stream when the session survived (the token was checked and is good)
        let script = StreamScript([.fail(EventStreamFailure.unauthorized), .stream(offer(7))])
        let first = EventStreamLoop(open: { try await script.open() }, sleep: { try await script.sleep($0) })
        for await _ in first.events() {}
        let second = EventStreamLoop(open: { try await script.open() }, sleep: { try await script.sleep($0) })
        for await event in second.events() {
            XCTAssertEqual(event.decoded(SendtoEventData.self)?.id, 7)
            break
        }
    }

    func testOtherFailuresAreNotReportedAsUnauthorized() async throws {
        let reported = Locked(0)
        let script = StreamScript([.fail(EventStreamFailure.status(503)), .fail(EventStreamFailure.notSignedIn), .fail(lost)])
        let (_, task) = run(script, onUnauthorized: { reported.withLock { $0 += 1 } })
        try await script.waitUntilHeld()
        task.cancel()
        await task.value
        XCTAssertEqual(reported.current, 0)
        XCTAssertEqual(script.seconds.prefix(3), [1, 2, 4])
    }

    func testAHalfEventLostWithTheConnectionIsNotDelivered() async throws {
        let script = StreamScript([.stream("event: sendto.offered\ndata: {\"deviceKey\":\"k\",", error: lost), .stream(offer(9))])
        let (received, task) = run(script)
        try await script.waitUntilHeld()
        task.cancel()
        await task.value
        XCTAssertEqual(received.current.map(\.type), [ServerEvent.sendtoOffered])
        XCTAssertEqual(received.current.first?.decoded(SendtoEventData.self)?.id, 9)
    }

    func testWhenTheListenerStopsTheConnectionIsClosedAndNothingIsOpenedAgain() async throws {
        let closed = Locked(false)
        let opened = Locked(0)
        let loop = EventStreamLoop<AsyncThrowingStream<UInt8, Error>>(open: {
            opened.withLock { $0 += 1 }
            return AsyncThrowingStream { continuation in
                for byte in ": connected\n\n".utf8 { continuation.yield(byte) }
                continuation.onTermination = { _ in closed.withLock { $0 = true } }
            }
        })
        let task = Task { for await _ in loop.events() {} }
        let deadline = Date().addingTimeInterval(5)
        while opened.current == 0, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(opened.current, 1)
        task.cancel()
        await task.value
        while !closed.current, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(closed.current, "the connection is closed")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(opened.current, 1, "no new connection after the listener left")
    }

    func testBreakingOutOfTheLoopStopsItToo() async throws {
        let script = StreamScript([.stream(offer(1)), .stream(offer(2)), .stream(offer(3))])
        // the wait after the first stream does not end by itself, so what stops the loop is the listener
        let loop = EventStreamLoop(open: { try await script.open() }, sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        var ids: [Int] = []
        for await event in loop.events() {
            ids.append(event.decoded(SendtoEventData.self)?.id ?? -1)
            break
        }
        XCTAssertEqual(ids, [1])
        try await Task.sleep(for: .milliseconds(100))
        let opened = script.opened
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(opened, 1)
        XCTAssertEqual(script.opened, 1, "the loop is not running any more")
    }
}

/// What the app's `open` makes of a response (`EventStreamFailure.failure`): the 401 mapping, and the answers that are no stream.
final class EventStreamResponseTests: XCTestCase {
    func testAnEventStreamIsAConnection() {
        XCTAssertNil(EventStreamFailure.failure(status: 200, contentType: "text/event-stream"))
        XCTAssertNil(EventStreamFailure.failure(status: 200, contentType: "Text/Event-Stream; charset=utf-8"))
        XCTAssertNil(EventStreamFailure.failure(status: 200, contentType: " text/event-stream"))
    }

    func test401IsUnauthorizedWhateverItBrings() {
        XCTAssertEqual(EventStreamFailure.failure(status: 401, contentType: "application/json"), .unauthorized)
        XCTAssertEqual(EventStreamFailure.failure(status: 401, contentType: nil), .unauthorized)
        XCTAssertEqual(EventStreamFailure.failure(status: 401, contentType: "text/event-stream"), .unauthorized)
    }

    func testOtherStatusesAreFailuresWithTheirStatus() {
        for status in [204, 301, 400, 403, 404, 429, 500, 502, 503] {
            XCTAssertEqual(EventStreamFailure.failure(status: status, contentType: "text/event-stream"), .status(status), "\(status)")
        }
    }

    func testA200ThatIsNoEventStreamIsAFailure() {
        XCTAssertEqual(EventStreamFailure.failure(status: 200, contentType: "text/html"), .status(200))
        XCTAssertEqual(EventStreamFailure.failure(status: 200, contentType: "application/json"), .status(200))
        XCTAssertEqual(EventStreamFailure.failure(status: 200, contentType: nil), .status(200))
        XCTAssertEqual(EventStreamFailure.failure(status: 200, contentType: ""), .status(200))
    }

    /// A 401 answered by the stream's own `open`, end to end through the loop: reported once, nothing sent again.
    func testAResponseOf401ThroughTheLoopIsReportedOnceAndEndsTheStream() async throws {
        let reported = Locked(0)
        let opened = Locked(0)
        let loop = EventStreamLoop<AsyncThrowingStream<UInt8, Error>>(
            open: {
                opened.withLock { $0 += 1 }
                if let failure = EventStreamFailure.failure(status: 401, contentType: "application/json") { throw failure }
                return AsyncThrowingStream { $0.finish() }
            },
            sleep: { _ in XCTFail("no wait after a 401") },
            onUnauthorized: { reported.withLock { $0 += 1 } }
        )
        for await _ in loop.events() {}
        XCTAssertEqual(reported.current, 1)
        XCTAssertEqual(opened.current, 1)
    }
}

/// The request the app-side stream sends.
final class EventsRequestTests: XCTestCase {
    func testTheRequestCarriesTheTokenTheLanguageAndAskForAnEventStream() throws {
        let client = APIClient(baseURL: URL(string: "http://tv.test:8420")!, token: "secret", language: "ru")
        let request = try XCTUnwrap(client.eventsRequest())
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.pathAndQuery, "/api/events?lang=ru")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer secret")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Language"), "ru")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        XCTAssertEqual(request.timeoutInterval, 75, "three of the server's 25-second beats")
    }

    func testTheTokenAndLanguageOfTheMomentAreUsedOnEveryConnection() throws {
        let client = APIClient(baseURL: URL(string: "http://tv.test:8420")!, token: "first", language: "en")
        XCTAssertEqual(client.eventsRequest()?.pathAndQuery, "/api/events?lang=en")
        client.token = "second"
        client.language = "ru"
        let request = try XCTUnwrap(client.eventsRequest())
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer second")
        XCTAssertEqual(request.pathAndQuery, "/api/events?lang=ru")
    }

    func testWithoutATokenThereIsNothingToSend() {
        let client = APIClient(baseURL: URL(string: "http://tv.test:8420")!, token: nil, language: "en")
        XCTAssertNil(client.eventsRequest())
    }
}
