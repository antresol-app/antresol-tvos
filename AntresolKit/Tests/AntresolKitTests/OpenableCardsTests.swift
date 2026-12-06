import Foundation
import XCTest
@testable import AntresolKit

/// «New Releases» (`tracked-new`) as servers write it: a followed title off the library is a TMDB
/// card with id 0 (no `id` is the same), so two of them share kind and id. A row keyed by kind and
/// id holds one identity several times, and opening such a card asks for `/api/items/0`; every
/// screen built on Home, music home and the Top Shelf gets only the cards it can open, each once.
/// A title off the library with a TMDB id (an addon's «Продолжить», a followed title) opens a title page, so it
/// stays; the Top Shelf, whose links are library item ids, keeps the library's cards alone.
final class OpenableCardsTests: XCTestCase {
    let base = URL(string: "http://tv.test:8420")!

    /// A library show, two titles off the library, one more without an id, and repeats.
    static let homeJSON = """
    {"hero":[{"id":5,"kind":"series","title":"Show"},{"id":5,"kind":"series","title":"Show"},
             {"id":0,"kind":"movie","title":"Far Film"}],
     "shelves":[
      {"id":"continue","title":"Continue","cards":[{"id":7,"kind":"movie","title":"Film","progress":0.4}]},
      {"id":"tracked-new","title":"New Releases","cards":[
        {"id":5,"kind":"series","title":"Show","subtitle":"S2 · E1"},
        {"id":0,"kind":"series","title":"Far Show","tmdbKind":"series","tmdbId":9001,"season":2,"episode":1},
        {"id":0,"kind":"series","title":"Other Far Show","tmdbKind":"series","tmdbId":9002,"season":1,"episode":3},
        {"kind":"movie","title":"Far Film","tmdbKind":"movie","tmdbId":9003}]},
      {"id":"watchlist","title":"Want","cards":[{"id":0,"kind":"movie","title":"Far Film"}]},
      {"id":"recent-movies","title":"Movies","cards":[
        {"id":7,"kind":"movie","title":"Film"},{"id":7,"kind":"movie","title":"Film"},{"id":7,"kind":"episode","title":"E"}]},
      {"id":"recent-series","title":"Series","cards":[{"id":5,"kind":"series","title":"Show"}]}
     ]}
    """

    func testCardWithoutIdDecodesAsOffTheLibrary() throws {
        let card = try JSONDecoder().decode(Card.self, from: Data(#"{"kind":"movie","title":"Far Film"}"#.utf8))
        XCTAssertEqual(card.id, 0)
        XCTAssertEqual(card.title, "Far Film")
        // one such card does not fail the whole response
        let home = try JSONDecoder().decode(HomeResponse.self, from: Data(Self.homeJSON.utf8))
        XCTAssertEqual(home.shelf("tracked-new")?.cards.map(\.id), [5, 0, 0, 0])
    }

    func testHomeKeepsOpenableCardsEachOnce() throws {
        let home = try JSONDecoder().decode(HomeResponse.self, from: Data(Self.homeJSON.utf8)).openable
        // the hero's page is the library's
        XCTAssertEqual(home.hero.map(\.id), [5])
        // "watchlist" held only a title with neither an id nor a TMDB id, so it is gone
        XCTAssertEqual(home.shelves.map(\.id), ["continue", "tracked-new", "recent-movies", "recent-series"])
        // the followed titles off the library carry a TMDB id: each opens a title page, once
        XCTAssertEqual(home.shelf("tracked-new")?.cards.map(\.id), [5, 0, 0, 0])
        XCTAssertEqual(home.shelf("tracked-new")?.cards.map(\.tmdbId), [0, 9001, 9002, 9003])
        // a movie and an episode of the same id are two cards
        XCTAssertEqual(home.shelf("recent-movies")?.cards.map(\.uniqueKey), ["movie-7", "episode-7"])
        // a shelf that needed nothing removed is the same value
        XCTAssertEqual(home.shelf("continue")?.cards.first?.progress, 0.4)
        for shelf in home.shelves {
            XCTAssertEqual(Set(shelf.cards.map(\.uniqueKey)).count, shelf.cards.count, shelf.id)
            XCTAssertTrue(shelf.cards.allSatisfy { $0.id > 0 || $0.isOnline }, shelf.id)
        }
    }

    func testAnOnlineCardIsOpenableWithATmdbIdAndNotWithout() throws {
        let cards = try JSONDecoder().decode(Shelf.self, from: Data(#"""
        {"id":"continue","title":"Continue","cards":[
          {"id":0,"kind":"series","title":"Far Show","tmdbKind":"series","tmdbId":9001,"season":2,"episode":1,"resumeSec":43,
           "addonId":"alpha","key":"addon:alpha:s9001"},
          {"id":0,"kind":"movie","title":"No TMDB id","tmdbKind":"movie"},
          {"id":0,"kind":"album","title":"Not a title","tmdbId":5},
          {"id":0,"kind":"movie","title":"Far Film","tmdbId":9003}]}
        """#.utf8)).openable.cards
        XCTAssertEqual(cards.map(\.title), ["Far Show", "Far Film"])
        let show = cards[0]
        XCTAssertTrue(show.isOnline)
        XCTAssertEqual(show.titleKind, "series")
        XCTAssertEqual(show.addonId, "alpha")
        XCTAssertEqual(show.key, "addon:alpha:s9001")
        XCTAssertEqual(show.season, 2)
        XCTAssertEqual(show.resumeSec, 43)
        XCTAssertEqual(show.wayTarget, WayTarget(kind: "series", tmdbId: 9001, inLibrary: false))
        // a card whose server wrote no `tmdbKind` still names its kind
        XCTAssertEqual(cards[1].titleKind, "movie")
        XCTAssertFalse(Card(id: 7, kind: .movie, title: "Library", tmdbId: 7).isOnline, "a library card is the library's")
    }

    func testOnlineCardsAreKeyedByTheirAddonsKeyElseTheTitle() {
        let a = Card(id: 0, kind: .series, title: "Far Show", tmdbKind: "series", tmdbId: 9001, addonId: "alpha", key: "addon:alpha:s9001")
        let b = Card(id: 0, kind: .series, title: "Far Show", tmdbKind: "series", tmdbId: 9001, addonId: "beta", key: "addon:beta:s9001")
        let followed = Card(id: 0, kind: .series, title: "Far Show", tmdbKind: "series", tmdbId: 9001)
        XCTAssertEqual(Set([a, b, followed].map(\.uniqueKey)).count, 3, "two addons' cards of a title are two cards in a row")
        XCTAssertEqual(followed.uniqueKey, "tmdb-series-9001")
        XCTAssertEqual(Shelf(id: "x", title: "", cards: [a, a, b, followed, followed]).openable.cards.map(\.uniqueKey), [a.uniqueKey, b.uniqueKey, followed.uniqueKey])
        XCTAssertEqual(Card(id: 7, kind: .movie, title: "Film").uniqueKey, "movie-7")
    }

    func testTheHeroStaysInTheLibrary() throws {
        let home = try JSONDecoder().decode(HomeResponse.self, from: Data(#"""
        {"hero":[{"id":0,"kind":"movie","title":"Far","tmdbId":9003},{"id":5,"kind":"series","title":"Show"}],"shelves":[]}
        """#.utf8)).openable
        XCTAssertEqual(home.hero.map(\.id), [5])
    }

    func testClientGivesScreensOnlyOpenableCards() async throws {
        let transport = MockTransport { request in
            switch request.pathAndQuery {
            case "/api/home?addons=1&family=1": return .json(Self.homeJSON)
            case "/api/music/home":
                return .json(#"""
                {"shelves":[{"id":"recent-albums","title":"Albums","cards":[
                   {"id":3,"kind":"album","title":"A"},{"id":3,"kind":"album","title":"A"},{"id":0,"kind":"album","title":"Far"}]},
                 {"id":"artists","title":"Artists","cards":[{"kind":"artist","title":"Far Artist"}]}]}
                """#)
            default: return .json("{}", status: 404)
            }
        }
        let client = APIClient(baseURL: base, token: "t", transport: transport)

        // Home asks for what is watched outside the library: the addons' «Продолжить» and the online «Family»
        let home = try await client.home(online: true)
        XCTAssertEqual(transport.requests.map(\.pathAndQuery), ["/api/home?addons=1&family=1"])
        XCTAssertEqual(home.shelves.map(\.id), ["continue", "tracked-new", "recent-movies", "recent-series"])
        XCTAssertEqual(home.shelf("tracked-new")?.cards.map(\.tmdbId), [0, 9001, 9002, 9003])
        XCTAssertEqual(home.hero.map(\.id), [5])
        // the screens that filter on top of it (no books on Apple TV) see the same cards
        XCTAssertEqual(home.withoutBooks.shelf("tracked-new")?.cards.map(\.tmdbId), [0, 9001, 9002, 9003])

        let music = try await client.musicHome()
        XCTAssertEqual(music.shelves.map(\.id), ["recent-albums"])
        XCTAssertEqual(music.shelf("recent-albums")?.cards.map(\.id), [3])
    }

    /// The Top Shelf's links open `antresol://item/<id>`, and id 0 is not a link.
    func testTopShelfHasNoCardOffTheLibrary() async throws {
        let json = """
        {"hero":[],"shelves":[
          {"id":"continue","title":"Continue","cards":[
            {"id":0,"kind":"series","title":"Far Show","progress":0.2},{"id":7,"kind":"movie","title":"Film","progress":0.4},
            {"id":0,"kind":"series","title":"Online Show","tmdbKind":"series","tmdbId":9001,"addonId":"alpha","key":"addon:alpha:s9001"},
            {"id":7,"kind":"movie","title":"Film","progress":0.4}]},
          {"id":"recent-movies","title":"Movies","cards":[
            {"id":0,"kind":"movie","title":"Far Film"},{"kind":"movie","title":"Far Film 2"},{"id":8,"kind":"movie","title":"Film 8"}]},
          {"id":"recent-series","title":"Series","cards":[
            {"id":0,"kind":"series","title":"Far Show"},{"id":0,"kind":"series","title":"Other Far Show"},{"id":5,"kind":"series","title":"Show"}]}]}
        """
        let home = try JSONDecoder().decode(HomeResponse.self, from: Data(json.utf8))
        let fromResponse = TopShelfPlan(home: home)

        // an online title has a page of its own, but no item id to link to: the Top Shelf asks for the library alone
        let transport = MockTransport { _ in .json(json) }
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        let fromClient = TopShelfPlan(home: try await client.home(online: false))
        XCTAssertEqual(transport.requests.map(\.pathAndQuery), ["/api/home"])

        for plan in [fromResponse, fromClient] {
            XCTAssertEqual(plan.sections.map(\.kind), [.continueWatching, .recentlyAdded])
            XCTAssertEqual(plan.sections[0].entries.map(\.card.id), [7])
            XCTAssertEqual(plan.sections[1].entries.map(\.card.id), [8, 5])
            XCTAssertTrue(plan.sections.flatMap(\.entries).allSatisfy { $0.displayURL != DeepLink.item(id: 0).url })
        }
    }

    /// A screen has to opt in to the addons' and the Family's online cards: the plain call asks for neither.
    func testHomeAsksForTheAddonsAndFamilyOnlyWhenAScreenOptsIn() async throws {
        let transport = MockTransport { _ in .json(Self.homeJSON) }
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        _ = try await client.home()
        _ = try await client.home(online: true)
        XCTAssertEqual(transport.requests.map(\.pathAndQuery), ["/api/home", "/api/home?addons=1&family=1"])
    }

    /// The «See All» grid of a Home shelf lists what the shelf lists, and every card in it opens by `Card.page`: a library
    /// card its item, an online card (id 0) its title's page, never `/api/items/0`.
    func testAnOnlineCardInAShelfGridOpensItsTitlePage() async throws {
        let transport = MockTransport { _ in .json(Self.homeJSON) }
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        let cards = try await client.home(online: true).withoutBooks.shelf("tracked-new")?.cards ?? []
        XCTAssertEqual(cards.map(\.page), [
            .item(cards[0]),
            .title(kind: "series", tmdbId: 9001),
            .title(kind: "series", tmdbId: 9002),
            .title(kind: "movie", tmdbId: 9003),
        ])
        guard case .item(let library) = cards[0].page else { return XCTFail("a library card opens its item") }
        XCTAssertEqual(library.id, 5)
        // a library card that carries a TMDB id too still opens its item
        let both = Card(id: 7, kind: .movie, title: "Film", tmdbId: 603)
        XCTAssertEqual(both.page, .item(both))
        // so does anything without a TMDB id, and an album with one: only a movie or show has a title page
        XCTAssertEqual(Card(id: 0, kind: .movie, title: "Far").page, .item(Card(id: 0, kind: .movie, title: "Far")))
        let album = Card(id: 0, kind: .album, title: "A", tmdbId: 9)
        XCTAssertEqual(album.page, .item(album))
    }

    /// A kid's profile: the server sends it no addon card and no Family shelf, so none shows and none is startable; the
    /// title's Family comes back empty.
    func testAKidProfileGetsNoAddonOrFamilyCards() async throws {
        let kidHome = """
        {"hero":[{"id":5,"kind":"series","title":"Show"}],"shelves":[
          {"id":"continue","title":"Continue","cards":[{"id":7,"kind":"movie","title":"Film","progress":0.4}]},
          {"id":"recent-movies","title":"Movies","cards":[{"id":7,"kind":"movie","title":"Film"}]}]}
        """
        let transport = MockTransport { request in
            switch request.pathAndQuery {
            case "/api/home?addons=1&family=1": return .json(kidHome)
            case "/api/title/series/9001/family": return .json(#"{"members":[]}"#)
            default: return .json("{}", status: 404)
            }
        }
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        let home = try await client.home(online: true)
        XCTAssertNil(home.shelf("family"))
        let cards = home.shelves.flatMap(\.cards)
        XCTAssertEqual(cards.map(\.id), [7, 7])
        XCTAssertTrue(cards.allSatisfy { !$0.isOnline && $0.addonId.isEmpty && $0.viewer == nil && $0.onlineStart == nil })
        let members = try await client.titleFamily(kind: "series", tmdbId: 9001)
        XCTAssertEqual(members, [])
        XCTAssertEqual(transport.requests.map(\.pathAndQuery), ["/api/home?addons=1&family=1", "/api/title/series/9001/family"])
    }

    // MARK: selecting an online card

    private static let familyCard = """
    {"id":0,"kind":"series","title":"Far Show","tmdbKind":"series","tmdbId":9001,"season":2,"episode":1,"resumeSec":43,
     "addonId":"alpha","key":"addon:alpha:s9001",
     "viewer":{"userId":4,"name":"Anna","avatar":"grad-3","positionMs":43000}}
    """

    func testAnOnlineCardStartsItsAddonsWayAtOnce() async throws {
        let own = try JSONDecoder().decode(Card.self, from: Data(#"{"id":0,"kind":"movie","title":"Far Film","tmdbId":9003,"addonId":"alpha","key":"addon:alpha:m9003"}"#.utf8))
        let start = try XCTUnwrap(own.onlineStart)
        XCTAssertEqual(start, OnlineStart(addonId: "alpha", target: WayTarget(kind: "movie", tmdbId: 9003, inLibrary: false)))
        XCTAssertNil(start.adoptFrom, "the profile's own record is the place")

        let transport = MockTransport { request in
            request.pathAndQuery == "/api/addons/alpha/x/app/run" ? .json(#"{"pick":true}"#) : .json("{}", status: 404)
        }
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        try await client.takePlace(of: start)
        _ = try await client.wayRun(addon: start.addonId, WayRunRequest(way: "watch", target: start.target, quick: true))
        // nothing is adopted; the run is `quick`, for the title, with no ref: the addon goes on from its record
        XCTAssertEqual(transport.requests.map { "\($0.httpMethod ?? "") \($0.pathAndQuery)" }, ["POST /api/addons/alpha/x/app/run"])
        let run = try XCTUnwrap(transport.requests.last?.bodyJSON)
        XCTAssertEqual(run["quick"] as? Bool, true)
        XCTAssertEqual(run["kind"] as? String, "movie")
        XCTAssertEqual(run["tmdbId"] as? Int, 9003)
        XCTAssertNil(run["ref"])
        XCTAssertNil(run["season"])
    }

    func testAMembersCardAdoptsTheirPlaceThenRunsQuick() async throws {
        let card = try JSONDecoder().decode(Card.self, from: Data(Self.familyCard.utf8))
        let start = try XCTUnwrap(card.onlineStart)
        XCTAssertEqual(start.adoptFrom, 4)
        XCTAssertEqual(card.viewerLine, "Anna · 0:43")

        let transport = MockTransport { request in
            switch request.pathAndQuery {
            case "/api/title/series/9001/adopt": return .noContent
            case "/api/addons/alpha/x/app/run": return .json(#"{"pick":true}"#)
            default: return .json("{}", status: 404)
            }
        }
        let client = APIClient(baseURL: base, token: "t", transport: transport)
        try await client.takePlace(of: start)
        _ = try await client.wayRun(addon: start.addonId, WayRunRequest(way: "watch", target: start.target, quick: true))
        XCTAssertEqual(
            transport.requests.map { "\($0.httpMethod ?? "") \($0.pathAndQuery)" },
            ["POST /api/title/series/9001/adopt", "POST /api/addons/alpha/x/app/run"], "the place first, then the run"
        )
        let adopt = try XCTUnwrap(transport.requests.first?.bodyJSON)
        XCTAssertEqual(adopt["userId"] as? Int, 4)
        XCTAssertEqual(adopt["addonId"] as? String, "alpha")
        XCTAssertEqual(transport.requests.last?.bodyJSON?["quick"] as? Bool, true)
    }

    func testAMemberWhoHasNotStartedHasNoPlaceToTake() throws {
        var card = try JSONDecoder().decode(Card.self, from: Data(Self.familyCard.utf8))
        card.viewer?.positionMs = 0
        XCTAssertNil(try XCTUnwrap(card.onlineStart).adoptFrom)
    }

    func testAMemberWithNoPlaceLeftIsNoErrorTheRunGoesOn() async throws {
        let start = try XCTUnwrap(JSONDecoder().decode(Card.self, from: Data(Self.familyCard.utf8)).onlineStart)
        let gone = APIClient(baseURL: base, token: "t", transport: MockTransport { _ in .json(#"{"error":"Не найдено"}"#, status: 404) })
        try await gone.takePlace(of: start)
        // an addon's own refusal is an error with its words: nothing starts
        let refused = APIClient(baseURL: base, token: "t", transport: MockTransport { _ in .json(#"{"error":"Нельзя"}"#, status: 409) })
        do {
            try await refused.takePlace(of: start)
            XCTFail("a refusal stops the start")
        } catch let error as APIError {
            XCTAssertEqual(error.serverMessage, "Нельзя")
        }
    }

    func testACardNoAddonSentOrOfTheLibraryStartsNothingByItself() throws {
        let followed = try JSONDecoder().decode(Card.self, from: Data(#"{"id":0,"kind":"series","title":"Far Show","tmdbKind":"series","tmdbId":9001}"#.utf8))
        XCTAssertTrue(followed.isOnline)
        XCTAssertNil(followed.onlineStart, "it opens its title page")
        XCTAssertNil(Card(id: 7, kind: .movie, title: "Film").onlineStart)
    }
}
