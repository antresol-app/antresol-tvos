import Foundation
import XCTest
@testable import AntresolKit

/// A catalogue's pages by cursor.
@MainActor
private final class Pages {
    var pages: [String: Result<CatalogPage, Error>] = [:]
    var asked: [String] = []

    func fetch(_ query: CatalogQuery, _ cursor: String?) async throws -> CatalogPage {
        let key = cursor ?? ""
        asked.append(key)
        let page = try XCTUnwrap(pages[key], "no page «\(key)»")
        return try page.get()
    }

    func page(_ refs: [String], next: String? = nil) -> Result<CatalogPage, Error> {
        .success(CatalogPage(items: refs.map { CatalogItem(ref: $0, title: $0) }, cursor: next))
    }
}

private let badCursor = APIError.server(status: 400, message: "bad", code: nil, retryAfter: nil)
private let broken = APIError.server(status: 502, message: "down", code: nil, retryAfter: nil)
private let query = CatalogQuery(addonId: "alpha", kind: "movie")
private func describe(_ error: Error) -> String? { "failed" }

@MainActor
final class CatalogListTests: XCTestCase {
    func testEmptyPagesAreWalkedOver() async {
        let server = Pages()
        server.pages = ["": server.page([], next: "1"), "1": server.page([], next: "2"), "2": server.page(["a", "b"])]
        let list = CatalogList()
        await list.load(query, fetch: server.fetch, describe: describe)
        XCTAssertEqual(list.items.map(\.ref), ["a", "b"])
        XCTAssertEqual(list.state, .loaded)
        XCTAssertEqual(server.asked, ["", "1", "2"])
    }

    func testNothingAtAllIsEmptyNotAnError() async {
        let server = Pages()
        server.pages = ["": server.page([])]
        let list = CatalogList()
        await list.load(query, fetch: server.fetch, describe: describe)
        XCTAssertEqual(list.state, .loaded)
        XCTAssertTrue(list.items.isEmpty)
    }

    func testThinPagesAreAskedForUntilTheScreenIsFullAndShownMeanwhile() async {
        let server = Pages()
        // a genre of shows: a couple of titles, then none, again and again
        for page in 0..<40 {
            server.pages[page == 0 ? "" : "\(page)"] = server.page(page % 2 == 0 ? ["a\(page)", "b\(page)"] : [], next: "\(page + 1)")
        }
        let list = CatalogList()
        var meanwhile: [(CatalogList.State, Int, Bool)] = []
        await list.load(query, fetch: { query, cursor in
            meanwhile.append((list.state, list.items.count, list.isLoadingMore))
            return try await server.fetch(query, cursor)
        }, describe: describe)
        XCTAssertEqual(list.items.count, 18)
        XCTAssertEqual(list.state, .loaded)
        XCTAssertFalse(list.isLoadingMore)
        // nothing yet: the page's own loading sign; then the cards so far with the sign under them
        XCTAssertEqual(meanwhile.first?.0, .loading)
        XCTAssertTrue(meanwhile.dropFirst().allSatisfy { $0.0 == .loaded && $0.1 > 0 && $0.2 })
    }

    func testManyEmptyPagesBeforeTheFirstTitleAreWalkedOver() async {
        let server = Pages()
        for page in 0..<120 {
            server.pages[page == 0 ? "" : "\(page)"] = server.page([], next: "\(page + 1)")
        }
        server.pages["120"] = server.page(["a"])
        let list = CatalogList()
        await list.load(query, fetch: server.fetch, describe: describe)
        XCTAssertEqual(list.items.map(\.ref), ["a"])
    }

    func testAnAddonThatNeverEndsIsNotAskedForEver() async {
        let same = Pages()
        same.pages = ["": same.page([], next: "x"), "x": same.page([], next: "x")]
        let list = CatalogList()
        await list.load(query, fetch: same.fetch, describe: describe)
        XCTAssertEqual(same.asked, ["", "x"])
        XCTAssertEqual(list.state, .loaded)

        var asked = 0
        let endless = CatalogList()
        await endless.load(query, fetch: { _, _ in
            asked += 1
            return CatalogPage(cursor: "\(asked)")
        }, describe: describe)
        XCTAssertEqual(asked, CatalogList.emptyLimit)
        XCTAssertEqual(endless.state, .loaded)
    }

    func testTheNextPageIsAppendedNearTheEnd() async {
        let server = Pages()
        let first = (0..<30).map { "a\($0)" }
        server.pages = ["": server.page(first, next: "1"), "1": server.page(["a29", "b"])]
        let list = CatalogList()
        await list.load(query, fetch: server.fetch, describe: describe)
        await list.more(after: list.items[0], fetch: server.fetch, describe: describe)
        XCTAssertEqual(server.asked, [""])
        await list.more(after: list.items[20], fetch: server.fetch, describe: describe)
        XCTAssertEqual(list.items.map(\.ref), first + ["b"])
        await list.more(after: list.items[30], fetch: server.fetch, describe: describe)
        XCTAssertEqual(server.asked, ["", "1"])
    }

    func testADeadCursorStartsAgainAndKeepsWhatIsShown() async {
        let server = Pages()
        let first = (0..<30).map { "a\($0)" }
        server.pages = ["": server.page(first, next: "old")]
        let list = CatalogList()
        await list.load(query, fetch: server.fetch, describe: describe)
        server.pages = ["old": .failure(badCursor), "": server.page(first, next: "new"), "new": server.page(["c"])]
        await list.more(after: list.items[29], fetch: server.fetch, describe: describe)
        XCTAssertEqual(list.items.map(\.ref), first + ["c"])
        XCTAssertEqual(server.asked, ["", "old", "", "new"])
        XCTAssertEqual(list.state, .loaded)
    }

    func testAFailedFirstPageSaysSoAndIsAskedAgain() async {
        let server = Pages()
        server.pages = ["": .failure(broken)]
        let list = CatalogList()
        await list.load(query, fetch: server.fetch, describe: describe)
        XCTAssertEqual(list.state, .failed("failed"))
        server.pages = ["": server.page(["a"])]
        await list.retry(fetch: server.fetch, describe: describe)
        XCTAssertEqual(list.items.map(\.ref), ["a"])
    }

    func testAFailedNextPageKeepsTheGrid() async {
        let server = Pages()
        // the screen is not full yet: the next page is asked for at once, and fails
        server.pages = ["": server.page(["a"], next: "1"), "1": .failure(broken)]
        let list = CatalogList()
        await list.load(query, fetch: server.fetch, describe: describe)
        XCTAssertEqual(server.asked, ["", "1"])
        await list.more(after: list.items[0], fetch: server.fetch, describe: describe)
        XCTAssertEqual(list.state, .loaded)
        XCTAssertEqual(list.items.map(\.ref), ["a"])
        server.pages["1"] = server.page(["b"])
        await list.more(after: list.items[0], fetch: server.fetch, describe: describe)
        XCTAssertEqual(list.items.map(\.ref), ["a", "b"])
    }

    func testTheSameQueryKeepsTheGridAndAnotherStartsOver() async {
        let server = Pages()
        server.pages = ["": server.page(["a"])]
        let list = CatalogList()
        await list.load(query, fetch: server.fetch, describe: describe)
        await list.load(query, fetch: server.fetch, describe: describe)
        XCTAssertEqual(server.asked.count, 1)
        server.pages = ["": server.page(["z"])]
        await list.load(CatalogQuery(addonId: "alpha", kind: "movie", genre: "g1"), fetch: server.fetch, describe: describe)
        XCTAssertEqual(list.items.map(\.ref), ["z"])
    }
}

final class CatalogModelTests: XCTestCase {
    func testTheCatalogueOfAnAddonAndItsFilters() throws {
        let info = try JSONDecoder().decode(AppInfo.self, from: Data(#"{"v":1,"ways":[],"catalog":{"label":"Provider","kinds":["movie"]}}"#.utf8))
        let snapshot = AddonCatalogSnapshot.merging([("alpha", info)])
        XCTAssertEqual(snapshot.catalogs(kind: "movie").map(\.label), ["Provider"])
        XCTAssertEqual(snapshot.catalogs(kind: "series"), [])
        XCTAssertFalse(snapshot.isEmpty)
        let none = try JSONDecoder().decode(AppInfo.self, from: Data(#"{"v":1,"ways":[],"catalog":{"label":"","kinds":[]}}"#.utf8))
        XCTAssertNil(none.catalog)

        let filters = try JSONDecoder().decode(CatalogFilters.self, from: Data(#"""
        {"genres":[{"id":"g1","label":"Drama"},{"id":"g1","label":"Twice"},{"label":"No id"}],"sorts":[{"id":"c1","label":"New"}]}
        """#.utf8))
        XCTAssertEqual(filters.genres.map(\.label), ["Drama"])
        XCTAssertEqual(filters.sorts(withGenre: nil).map(\.id), ["c1"])
        XCTAssertEqual(filters.sorts(withGenre: "g1"), [])
    }

    func testOpeningIsATitleOrAWaysRef() throws {
        func open(_ json: String) throws -> CatalogOpening { try JSONDecoder().decode(CatalogOpening.self, from: Data(json.utf8)) }
        XCTAssertEqual(try open(#"{"tmdbId":603}"#), .title(tmdbId: 603))
        XCTAssertEqual(try open(#"{"way":"go","ref":"t:1"}"#), .way(id: "go", ref: "t:1"))
        XCTAssertThrowsError(try open("{}"))
    }

    /// An entry no title fits is played by its ref alone: no `tmdbId` goes to the addon.
    func testAStepAndARunByRefCarryNoTitleId() throws {
        let target = WayTarget(kind: "movie", tmdbId: 0, inLibrary: false)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let step = String(decoding: try encoder.encode(WayStepRequest(way: "go", target: target, ref: "t:1")), as: UTF8.self)
        XCTAssertEqual(step, #"{"kind":"movie","ref":"t:1","way":"go"}"#)
        let run = String(decoding: try encoder.encode(WayRunRequest(way: "go", target: target, ref: "f:1")), as: UTF8.self)
        XCTAssertFalse(run.contains("tmdbId"))
    }

    func testTheItemsCallNamesTheQueryAndCursor() async throws {
        let transport = MockTransport { _ in .json(#"{"items":[{"ref":"r","title":"T","year":0,"badges":["4K"]}],"cursor":""}"#) }
        let client = APIClient(baseURL: URL(string: "http://server.test")!, token: "t", transport: transport)
        let page = try await client.catalogItems(CatalogQuery(addonId: "alpha", kind: "series", genre: "g1"), cursor: "c+1")
        XCTAssertEqual(page.items.first?.badges, ["4K"])
        XCTAssertNil(page.items.first?.year)
        XCTAssertNil(page.cursor)
        XCTAssertEqual(transport.requests.first?.pathAndQuery, "/api/addons/alpha/x/app/catalog/items?kind=series&genre=g1&cursor=c%2B1")
    }
}
