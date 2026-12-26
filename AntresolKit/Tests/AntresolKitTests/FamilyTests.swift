import Foundation
import XCTest
@testable import AntresolKit

/// «Семья»: the other profiles' places in a title and «Продолжить с их места», as the web's
/// FamilyProgress has them (the same cases as its tests).
final class FamilyTests: XCTestCase {
    private let base = URL(string: "http://tv.test:8420")!

    private func client(_ transport: MockTransport) -> APIClient {
        APIClient(baseURL: base, token: "t", language: "ru", transport: transport)
    }

    private func member(_ id: Int = 2, _ name: String = "Alex", item: Int = 10, position: Int = 0, duration: Int = 0, fraction: Double = 0,
                        finished: Bool = false, season: Int? = nil, episode: Int? = nil, next: Bool = false, done: Int = 0, total: Int = 0) -> FamilyMember {
        FamilyMember(userId: id, name: name, itemId: item, positionMs: position, durationMs: duration, fraction: fraction, finished: finished,
                     season: season, episode: episode, next: next, done: done, total: total)
    }

    private let minute = 60_000

    // MARK: decoding

    static let answer = #"""
    {"members":[
      {"userId":2,"name":"Alex","avatar":"grad-3","photo":"/api/profiles/2/photo?v=1","isKid":false,"itemId":11,"positionMs":1020000,"durationMs":2700000,
       "fraction":0.38,"finished":false,"updatedAt":"2026-11-25T10:00:00.123456789Z","season":1,"episode":2,"title":"Pilot","done":1,"total":3},
      {"userId":3,"name":"Living Room","ownerName":"Max","avatar":"grad-9","itemId":11,"next":true,"updatedAt":"2026-11-25T09:00:00Z","season":1,"episode":2},
      {"name":"no id","itemId":5},
      {"userId":5,"name":"no item"},
      {"userId":4,"name":"Kim","itemId":12,"finished":true,"fraction":"wrong","positionMs":"x","updatedAt":"yesterday"}
    ]}
    """#

    func testMembersDecodeAndTheBrokenOnesAreDropped() async throws {
        let transport = MockTransport { _ in .json(Self.answer) }
        let list = try await client(transport).family(itemId: 7)
        XCTAssertEqual(list.map(\.name), ["Alex", "Living Room", "Kim"])
        let mama = list[0]
        XCTAssertEqual(mama.itemId, 11)
        XCTAssertEqual(mama.positionMs, 1_020_000)
        XCTAssertEqual(mama.season, 1)
        XCTAssertEqual(mama.title, "Pilot")
        XCTAssertEqual(mama.done, 1)
        XCTAssertEqual(mama.total, 3)
        XCTAssertEqual(mama.updatedAt, Timestamp.parse("2026-11-25T10:00:00.123456789Z"))
        XCTAssertEqual(mama.avatarPreset, .grad3)
        XCTAssertEqual(mama.photo, "/api/profiles/2/photo?v=1")
        XCTAssertEqual(mama.listName, "Alex")
        let device = list[1]
        XCTAssertEqual(device.listName, "Living Room · Max")
        XCTAssertEqual(device.avatarPreset, .fallback, "an avatar this app does not know is the grey one")
        XCTAssertTrue(device.next)
        // wrong types fall back, they do not fail the list
        let granny = list[2]
        XCTAssertTrue(granny.finished)
        XCTAssertEqual(granny.positionMs, 0)
        XCTAssertEqual(granny.fraction, 0)
        XCTAssertNil(granny.updatedAt)
        let seen = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(seen.httpMethod, "GET")
        XCTAssertEqual(seen.pathAndQuery, "/api/items/7/family")
    }

    func testNobodyIsAnEmptyListAndSoIsAServerWithoutIt() async throws {
        let none = try await client(MockTransport { _ in .json(#"{"members":[]}"#) }).family(itemId: 7)
        XCTAssertEqual(none, [])
        let missing = try await client(MockTransport { _ in .json("{}") }).family(itemId: 7)
        XCTAssertEqual(missing, [])
        for status in [400, 404, 405] {
            let older = try await client(MockTransport { _ in .json(#"{"error":"x"}"#, status: status) }).family(itemId: 7)
            XCTAssertEqual(older, [], "\(status)")
        }
        do {
            _ = try await client(MockTransport { _ in .json(#"{"error":"x"}"#, status: 500) }).family(itemId: 7)
            XCTFail("a server error is an error")
        } catch let error as APIError {
            XCTAssertEqual(error.statusCode, 500)
        }
    }

    func testAdoptPostsOnlyWhoseProgress() async throws {
        let transport = MockTransport { _ in .json(#"{"positionMs":2000000}"#) }
        try await client(transport).adoptProgress(itemId: 42, userId: 7)
        let seen = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(seen.httpMethod, "POST")
        XCTAssertEqual(seen.pathAndQuery, "/api/progress/42/adopt")
        let body = try JSONSerialization.jsonObject(with: try XCTUnwrap(seen.httpBody)) as? [String: Any]
        XCTAssertEqual(body as? [String: Int], ["userId": 7])
        XCTAssertEqual(transport.requests.count, 1, "only the profile's own progress is written: the server copies theirs")
    }

    func testAnAdoptTheServerRefusesIsAnError() async {
        let transport = MockTransport { _ in .json(#"{"error":"Не найдено"}"#, status: 404) }
        do {
            try await client(transport).adoptProgress(itemId: 42, userId: 7)
            XCTFail("a 404 is an error: nothing may start")
        } catch let error as APIError {
            XCTAssertEqual(error.statusCode, 404)
        } catch {
            XCTFail("\(error)")
        }
    }

    // MARK: a title off the library

    /// What `GET /api/title/{kind}/{tmdbId}/family` answers: places in an addon's history, `itemId` 0, the addon named.
    static let titleAnswer = #"""
    {"members":[
      {"userId":4,"name":"Anna","avatar":"grad-3","isKid":false,"itemId":0,"positionMs":43000,"durationMs":0,"fraction":0,"finished":false,
       "updatedAt":"2026-12-06T18:00:00Z","season":2,"episode":1,"addonId":"alpha"},
      {"userId":5,"name":"Boris","avatar":"grad-9","itemId":0,"next":true,"updatedAt":"2026-12-05T18:00:00Z","season":2,"episode":2,"addonId":"alpha"}
    ]}
    """#

    func testATitleOffTheLibraryHasItsFamilyByTmdbId() async throws {
        let transport = MockTransport { _ in .json(Self.titleAnswer) }
        let list = try await client(transport).titleFamily(kind: "series", tmdbId: 9001)
        let seen = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(seen.httpMethod, "GET")
        XCTAssertEqual(seen.pathAndQuery, "/api/title/series/9001/family")
        XCTAssertEqual(list.map(\.name), ["Anna", "Boris"])
        XCTAssertEqual(list.map(\.itemId), [0, 0], "no library item: the place is the addon's")
        XCTAssertEqual(list.map(\.addonId), ["alpha", "alpha"])
        XCTAssertEqual(list[0].season, 2)
        XCTAssertEqual(list[0].place(.series), .episode(FamilyCode(season: 2, episode: 1), minutes: 1))
        XCTAssertTrue(list[0].adopts)
        XCTAssertEqual(list[1].jump(.series), .watchEpisode(FamilyCode(season: 2, episode: 2)))
        XCTAssertFalse(list[1].adopts)
        // a library place carries no addon
        let library = try await client(MockTransport { _ in .json(Self.answer) }).family(itemId: 7)
        XCTAssertEqual(Set(library.map(\.addonId)), [""])
    }

    func testTheFamilyOfATitleOnAnOlderCoreOrOverTheLimitIsEmpty() async throws {
        for status in [400, 404, 405] {
            let none = try await client(MockTransport { _ in .json(#"{"error":"x"}"#, status: status) }).titleFamily(kind: "movie", tmdbId: 9003)
            XCTAssertEqual(none, [], "\(status)")
        }
        let kid = try await client(MockTransport { _ in .json(#"{"members":[]}"#) }).titleFamily(kind: "movie", tmdbId: 9003)
        XCTAssertEqual(kid, [])
        do {
            _ = try await client(MockTransport { _ in .json(#"{"error":"x"}"#, status: 502) }).titleFamily(kind: "movie", tmdbId: 9003)
            XCTFail("a server error is an error")
        } catch let error as APIError {
            XCTAssertEqual(error.statusCode, 502)
        }
    }

    func testOnlyAMovieOrAShowIsAskedFor() async {
        let transport = MockTransport { _ in .json("{}") }
        for (kind, id) in [("album", 5), ("movie", 0), ("../items", 1)] {
            do {
                _ = try await client(transport).titleFamily(kind: kind, tmdbId: id)
                XCTFail("\(kind) \(id)")
            } catch {}
            do {
                try await client(transport).adoptTitle(kind: kind, tmdbId: id, userId: 1, addonId: "alpha")
                XCTFail("\(kind) \(id)")
            } catch {}
        }
        XCTAssertTrue(transport.requests.isEmpty, "a path never leaves the title's")
    }

    func testAdoptingATitlesPlaceNamesTheProfileAndTheAddon() async throws {
        let transport = MockTransport { _ in .noContent }
        try await client(transport).adoptTitle(kind: "series", tmdbId: 9001, userId: 4, addonId: "alpha")
        let seen = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(seen.httpMethod, "POST")
        XCTAssertEqual(seen.pathAndQuery, "/api/title/series/9001/adopt")
        let body = try XCTUnwrap(seen.bodyJSON)
        XCTAssertEqual(body["userId"] as? Int, 4)
        XCTAssertEqual(body["addonId"] as? String, "alpha")
        XCTAssertEqual(Set(body.keys), ["userId", "addonId"])
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testAnAddonsRefusalOfAnAdoptIsItsWords() async {
        let transport = MockTransport { _ in .json(#"{"error":"Нельзя продолжить"}"#, status: 409) }
        do {
            try await client(transport).adoptTitle(kind: "series", tmdbId: 9001, userId: 4, addonId: "alpha")
            XCTFail("nothing may start after a refusal")
        } catch let error as APIError {
            XCTAssertEqual(error.statusCode, 409)
            XCTAssertEqual(error.serverMessage, "Нельзя продолжить")
        } catch {
            XCTFail("\(error)")
        }
    }

    /// «Продолжить отсюда» of a member on a title off the library: their place first, then the run, `quick`.
    func testContinuingFromAMemberAdoptsThenRunsQuick() async throws {
        let transport = MockTransport { request in
            switch request.pathAndQuery {
            case "/api/title/series/9001/family": return .json(Self.titleAnswer)
            case "/api/title/series/9001/adopt": return .noContent
            case "/api/addons/alpha/x/app/run": return .json(#"{"pick":true}"#)
            default: return .json("{}", status: 404)
            }
        }
        let api = client(transport)
        let found = try await api.titleFamily(kind: "series", tmdbId: 9001)
        let anna = try XCTUnwrap(found.first)
        XCTAssertTrue(anna.adopts)
        try await api.adoptTitle(kind: "series", tmdbId: 9001, userId: anna.userId, addonId: anna.addonId)
        let target = WayTarget(kind: "series", tmdbId: 9001, inLibrary: false)
        _ = try await api.wayRun(addon: anna.addonId, WayRunRequest(way: "watch", target: target, quick: true))
        XCTAssertEqual(transport.requests.map { $0.pathAndQuery }, [
            "/api/title/series/9001/family", "/api/title/series/9001/adopt", "/api/addons/alpha/x/app/run",
        ])
        XCTAssertEqual(transport.requests.last?.bodyJSON?["quick"] as? Bool, true)
    }

    // MARK: places

    func testASeriesSaysWhereEachProfileIs() {
        let at = member(item: 11, position: 17 * minute, duration: 45 * minute, fraction: 0.38, season: 1, episode: 2, done: 1, total: 3)
        XCTAssertEqual(at.place(.series), .episode(FamilyCode(season: 1, episode: 2), minutes: 17))
        XCTAssertEqual(at.jump(.series), .watchEpisodeAt(FamilyCode(season: 1, episode: 2), clock: "17:00"))
        XCTAssertTrue(at.adopts)

        let next = member(3, "Sam", item: 11, season: 1, episode: 2, next: true, done: 1, total: 3)
        XCTAssertEqual(next.place(.series), .upNext(FamilyCode(season: 1, episode: 2)))
        XCTAssertEqual(next.jump(.series), .watchEpisode(FamilyCode(season: 1, episode: 2)))
        XCTAssertFalse(next.adopts, "a next episode just starts: nothing of theirs to take")

        let done = member(4, "Kim", finished: true, done: 3, total: 3)
        XCTAssertEqual(done.place(.series), .allWatched)
        XCTAssertEqual(done.jump(.series), .none)
        XCTAssertFalse(done.adopts)

        // an episode begun and left within the first half minute: the code alone
        let barely = member(item: 11, position: 10_000, season: 2, episode: 5)
        XCTAssertEqual(barely.place(.series), .episode(FamilyCode(season: 2, episode: 5), minutes: 0))
        // not started at all (no position): the episode from its start
        let fresh = member(item: 11, season: 2, episode: 5)
        XCTAssertEqual(fresh.jump(.series), .watchEpisode(FamilyCode(season: 2, episode: 5)))
        XCTAssertFalse(fresh.adopts)
    }

    func testAMovieOrEpisodeSaysTheTimeOfTheLength() {
        let at = member(position: 34 * minute, duration: 110 * minute)
        XCTAssertEqual(at.place(.movie), .time(positionMinutes: 34, clock: "34:00", durationMinutes: 110))
        XCTAssertEqual(at.place(.episode), at.place(.movie))
        XCTAssertEqual(member(position: 2_000_000, duration: 6_000_000).jump(.movie), .watchAt(clock: "33:20"))
        XCTAssertEqual(member(position: 3_723_000, duration: 6_000_000).jump(.episode), .watchAt(clock: "1:02:03"))
        // under half a minute: the clock stands in for the minutes
        XCTAssertEqual(member(position: 20_000, duration: 60_000).place(.movie), .time(positionMinutes: 0, clock: "0:20", durationMinutes: 1))
        // no known length
        XCTAssertEqual(member(position: 5 * minute).place(.movie), .time(positionMinutes: 5, clock: "5:00", durationMinutes: 0))
        // started with no position: nothing to continue
        XCTAssertEqual(member().jump(.movie), .none)
        XCTAssertFalse(member().adopts)

        let finished = member(finished: true)
        XCTAssertEqual(finished.place(.movie), .watched)
        XCTAssertEqual(finished.place(.episode), .watched)
        XCTAssertEqual(finished.jump(.movie), .none)
    }

    func testTheRingIsASeriesShareOrTheItemsOwn() {
        XCTAssertEqual(member(fraction: 0.3, done: 2, total: 4).ring, 0.5)
        XCTAssertEqual(member(fraction: 0.3).ring, 0.3)
        XCTAssertEqual(member(fraction: 7).ring, 1)
        XCTAssertEqual(member(fraction: -1).ring, 0)
        XCTAssertEqual(member(fraction: 0.3, finished: true, done: 1, total: 4).ring, 1)
        XCTAssertEqual(member(done: 9, total: 4).ring, 1)
    }

    func testAdoptingNeedsAPositionOrAReaderPlace() {
        XCTAssertTrue(member(position: 1).adopts)
        XCTAssertFalse(member(position: 1, next: true).adopts)
        XCTAssertFalse(member(position: 1, finished: true).adopts)
        var reader = member()
        reader.locator = "page:3"
        XCTAssertTrue(reader.adopts)
    }

    func testAPlaceToLookAtIsStartedUnfinishedAndInThisItem() {
        XCTAssertTrue(member(item: 10, position: 1).hasPlace(in: 10))
        XCTAssertTrue(member(item: 10, fraction: 0.1).hasPlace(in: 10))
        XCTAssertFalse(member(item: 11, position: 1).hasPlace(in: 10), "another episode")
        XCTAssertFalse(member(item: 10, position: 1, finished: true).hasPlace(in: 10))
        XCTAssertFalse(member(item: 10).hasPlace(in: 10))
    }

    func testTheKindOfAPage() {
        XCTAssertEqual(FamilyKind(.movie), .movie)
        XCTAssertEqual(FamilyKind(.episode), .episode)
        XCTAssertEqual(FamilyKind(.series), .series)
        XCTAssertEqual(FamilyKind(.season), .series, "a season's page is its series'")
        XCTAssertNil(FamilyKind(.album))
        XCTAssertNil(FamilyKind(.book))
    }

    func testTheSpecialsCodeIsSeasonZero() {
        XCTAssertTrue(member(season: 0, episode: 3).code.isSpecial)
        XCTAssertFalse(member(season: 1, episode: 3).code.isSpecial)
    }

    // MARK: the folded line

    func testNothingIsShownWhenNobodyHasProgress() {
        XCTAssertNil(FamilyLine([], kind: .movie))
    }

    func testTheLineIsTheNewestAndHowManyMore() throws {
        let members = [
            member(2, "Alex", item: 11, position: 17 * minute, season: 1, episode: 2),
            member(3, "Sam", item: 11, season: 1, episode: 2, next: true),
            member(4, "Kim", finished: true),
        ]
        let line = try XCTUnwrap(FamilyLine(members, kind: .series))
        XCTAssertEqual(line.first.name, "Alex")
        XCTAssertEqual(line.place, .episode(FamilyCode(season: 1, episode: 2), minutes: 17))
        XCTAssertEqual(line.more, 2)
        XCTAssertEqual(line.shown.count, 3)
        XCTAssertEqual(line.hiddenFaces, 0)
        let one = try XCTUnwrap(FamilyLine([members[0]], kind: .series))
        XCTAssertEqual(one.more, 0)
    }

    func testTheLineShowsFourFacesThenTheRest() throws {
        let six = (1...6).map { member($0, "P\($0)", position: 1) }
        let line = try XCTUnwrap(FamilyLine(six, kind: .movie))
        XCTAssertEqual(line.shown.map(\.userId), [1, 2, 3, 4])
        XCTAssertEqual(line.hiddenFaces, 2)
        XCTAssertEqual(line.more, 5)
    }

    func testWhenEveryoneIsDoneThereIsNothingToContinue() throws {
        let line = try XCTUnwrap(FamilyLine([member(finished: true), member(3, "Max", finished: true)], kind: .movie))
        XCTAssertTrue(line.members.allSatisfy { $0.jump(.movie) == .none })
    }

    // MARK: when

    func testWhenIsSecondsMinutesHoursYesterdayThenTheDate() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func ago(_ seconds: Double) -> FamilyWhen? { FamilyWhen.since(now.addingTimeInterval(-seconds), now: now) }
        XCTAssertEqual(ago(5), .now)
        XCTAssertEqual(ago(59), .now)
        XCTAssertEqual(ago(60), .minutes(1))
        XCTAssertEqual(ago(59 * 60 + 59), .minutes(59))
        XCTAssertEqual(ago(2 * 3600 + 10), .hours(2))
        XCTAssertEqual(ago(23 * 3600), .hours(23))
        XCTAssertEqual(ago(30 * 3600), .yesterday)
        XCTAssertEqual(ago(3 * 86400), .date(now.addingTimeInterval(-3 * 86400)))
        XCTAssertEqual(FamilyWhen.since(now.addingTimeInterval(500), now: now), .now, "a clock a little ahead is just now")
        XCTAssertNil(FamilyWhen.since(nil, now: now))
    }

    // MARK: the player's hold

    func testAPeekedPlaceIsNotSavedUntilItPlaysOn() {
        var hold = FamilyHold(position: 600, target: 2000, since: 100)
        // the seek has not landed yet: the player still shows where it was
        XCTAssertEqual(hold.saved(now: 600, clock: 100.2).position, 600)
        XCTAssertFalse(hold.saved(now: 600, clock: 100.4).release)
        XCTAssertFalse(hold.arrived)
        // at the target, and for five seconds after: the place from before the jump is saved
        XCTAssertEqual(hold.saved(now: 2000, clock: 101).position, 600)
        XCTAssertEqual(hold.saved(now: 2000.25, clock: 101.25).position, 600)
        XCTAssertTrue(hold.arrived)
        XCTAssertEqual(hold.saved(now: 2004.9, clock: 106).position, 600)
        XCTAssertFalse(hold.saved(now: 2004.9, clock: 106).release)
        // it played on there: the real position, and the hold is over
        let played = hold.saved(now: 2005, clock: 106.2)
        XCTAssertEqual(played.position, 2005)
        XCTAssertTrue(played.release)
    }

    func testASeekInFlightThatShowsTheOldPlaceAgainDoesNotEndTheHold() {
        // the player says the target the moment the seek is asked for, then the old place until it lands
        var hold = FamilyHold(position: 600, target: 2000, since: 100)
        XCTAssertEqual(hold.saved(now: 2000, clock: 100).position, 600)
        let flipped = hold.saved(now: 600, clock: 100.75)
        XCTAssertEqual(flipped.position, 600)
        XCTAssertFalse(flipped.release, "the old place is not «went elsewhere» before the player has arrived")
        // it lands: two readings at the target in a row, and the hold is on
        XCTAssertEqual(hold.saved(now: 2000, clock: 101).position, 600)
        XCTAssertEqual(hold.saved(now: 2000.25, clock: 101.25).position, 600)
        XCTAssertTrue(hold.arrived)
        XCTAssertFalse(hold.saved(now: 2003, clock: 104).release)
    }

    func testAPlayerThatLeavesRightAfterThePeekSavesTheOldPlace() {
        // one reading at the target (paused there), then the player closes: the place before the jump
        var hold = FamilyHold(position: 600, target: 2000, since: 100)
        XCTAssertEqual(hold.saved(now: 2000, clock: 102).position, 600)
    }

    func testAPeekedPlaceIsLetGoWhenTheViewerGoesElsewhere() {
        var hold = FamilyHold(position: 600, target: 2000, since: 0)
        _ = hold.saved(now: 2000, clock: 1)
        _ = hold.saved(now: 2000.25, clock: 1.25)
        let elsewhere = hold.saved(now: 900, clock: 3)
        XCTAssertEqual(elsewhere.position, 900)
        XCTAssertTrue(elsewhere.release)
    }

    func testAPeekThePlayerNeverReachesIsGivenUp() {
        var hold = FamilyHold(position: 600, target: 2000, since: 0)
        XCTAssertFalse(hold.saved(now: 610, clock: 19).release)
        let gaveUp = hold.saved(now: 612, clock: 21)
        XCTAssertEqual(gaveUp.position, 612)
        XCTAssertTrue(gaveUp.release)
    }

    func testTheClock() {
        XCTAssertEqual(FamilyMember.clock(seconds: 0), "0:00")
        XCTAssertEqual(FamilyMember.clock(seconds: 59.9), "0:59")
        XCTAssertEqual(FamilyMember.clock(seconds: 2040), "34:00")
        XCTAssertEqual(FamilyMember.clock(seconds: 3723), "1:02:03")
        XCTAssertEqual(FamilyMember.clock(seconds: -4), "0:00")
        XCTAssertEqual(FamilyMember.clock(seconds: .nan), "0:00")
    }
}
