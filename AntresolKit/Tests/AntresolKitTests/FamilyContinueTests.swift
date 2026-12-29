import Foundation
import XCTest
@testable import AntresolKit

/// The Family profile's «Продолжить» names whose place each card is, and a member goes back to its own mark: the
/// library's (`POST /api/progress/{id}/own`) and the addon's (`x/app/own`), with the words the app shows for them
/// (the web's «Моя отметка · С1, Э2 0:43» and «Вернуться к своей отметке С1, Э2 0:43»).
final class FamilyContinueTests: XCTestCase {
    private let base = URL(string: "http://tv.test:8420")!

    private func client(_ transport: MockTransport) -> APIClient {
        APIClient(baseURL: base, token: "t", language: "ru", transport: transport)
    }

    // MARK: the app's words, from its Russian catalog

    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func russian(_ key: String) throws -> String {
        let file = Self.root.appendingPathComponent("AntresolTV/Resources/ru.lproj/Localizable.strings")
        let text = try String(contentsOf: file, encoding: .utf8)
        for match in text.matches(of: #/(?m)^"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)";/#) where String(match.1) == key {
            return String(match.2)
        }
        throw XCTSkip("«\(key)» is not in the Russian catalog")
    }

    /// `%@`, `%lld` filled in order, as `String(localized:)` does with the catalog's text.
    private func fill(_ format: String, _ args: [String]) -> String {
        var out = format
        for arg in args {
            guard let range = out.range(of: #"%(?:lld|@)"#, options: .regularExpression) else { break }
            out.replaceSubrange(range, with: arg)
        }
        return out
    }

    private func ruPlace(_ place: OwnPlace) throws -> String {
        let code = try russian("S%lld E%lld"), watched = try russian("watched")
        return place.text(code: { fill(code, [String($0.season), String($0.episode)]) }, watched: watched)
    }

    // MARK: the Family profile's «Продолжить»

    func testTheFamilysContinueCardsNameTheirViewer() throws {
        let home = try Samples.decode(HomeResponse.self, "home-family.json")
        let cards = try XCTUnwrap(home.shelf("continue")).cards
        XCTAssertEqual(cards.count, 3)
        let anna = try XCTUnwrap(cards[0].viewer)
        XCTAssertEqual(anna.userId, 4)
        XCTAssertEqual(anna.name, "Anna")
        XCTAssertEqual(anna.avatar, "grad-3")
        XCTAssertEqual(anna.photo, "/api/profiles/4/photo?v=2")
        XCTAssertEqual(anna.positionMs, 43000)
        XCTAssertNil(cards[1].viewer)
        XCTAssertEqual(cards[2].viewer?.photo, "")
    }

    func testTheCardsLineIsTheViewerAndTheirPlace() throws {
        let cards = try XCTUnwrap(Samples.decode(HomeResponse.self, "home-family.json").shelf("continue")).cards
        XCTAssertEqual(cards[0].viewerLine, "Anna · 0:43")
        XCTAssertNil(cards[1].viewerLine, "a card of the Family's own keeps its line")
        XCTAssertEqual(cards[2].viewerLine, "Boris", "at the start: the name alone")
        let long = Card(id: 1, kind: .movie, title: "Long", viewer: CardViewer(userId: 2, name: "Anna", positionMs: 4_521_000))
        XCTAssertEqual(long.viewerLine, "Anna · 1:15:21")
    }

    // MARK: the own mark in the progress

    func testProgressCarriesTheOwnMarkAndTheFamily() throws {
        let progress = try Samples.decode(PlaybackProgress.self, "progress-own.json")
        XCTAssertEqual(progress.own, OwnMark(itemId: 32, season: 1, episode: 2, positionMs: 43000, played: false))
        XCTAssertEqual(progress.viaFamily, FamilyRef(id: 9, name: "Family"))
        let plain = try Samples.decode(PlaybackProgress.self, "progress-get.json")
        XCTAssertNil(plain.own)
        XCTAssertNil(plain.viaFamily)
        XCTAssertNil(OwnMarkReturn.library(plain, itemId: 7), "no mark: nothing to go back to")
    }

    func testThePlaceReadsAsTheWebSaysIt() throws {
        XCTAssertEqual(try ruPlace(OwnMark(itemId: 32, season: 1, episode: 2, positionMs: 43000).place), "С1, Э2 0:43")
        XCTAssertEqual(try ruPlace(OwnMark(itemId: 19, positionMs: 43000).place), "0:43", "a movie: the clock alone")
        XCTAssertEqual(try ruPlace(OwnMark(itemId: 32, season: 1, episode: 2, positionMs: 43000, played: true).place), "С1, Э2 просмотрено")
        XCTAssertEqual(try ruPlace(AddonPlace(season: 2, episode: 7, positionMs: 61000).place), "С2, Э7 1:01")
        XCTAssertEqual(try ruPlace(AddonPlace(positionMs: 3_700_000).place), "1:01:40")
    }

    // MARK: «Продолжить?» of a member

    func testThePromptOffersTheFamilysPlaceAndTheOwnMark() throws {
        var progress = try Samples.decode(PlaybackProgress.self, "progress-own.json")
        progress.positionMs = 720_000
        let back = try XCTUnwrap(OwnMarkReturn.library(progress, itemId: 32))
        XCTAssertEqual(back.family, "Family")
        let primary = fill(try russian("Continue from %@ · %@"), [FamilyMember.clock(seconds: 720), try XCTUnwrap(back.family)])
        let own = fill(try russian("My Mark · %@"), [try ruPlace(back.place)])
        XCTAssertEqual(primary, "Продолжить с 12:00 · Family")
        XCTAssertEqual(own, "Моя отметка · С1, Э2 0:43")
    }

    func testAKidIsOfferedItsOwnMarkLikeAnyMember() {
        // the pages show a kid's own mark; so does the prompt (the other profiles' places stay hidden from a kid)
        XCTAssertEqual(FamilyResume.scope(requested: .series, fromBeginning: false, cardIsSeries: true, kid: true), .none)
        XCTAssertEqual(FamilyResume.ownScope(requested: .series, fromBeginning: false, cardIsSeries: true), .series)
        XCTAssertEqual(FamilyResume.ownScope(requested: .sameItem, fromBeginning: false, cardIsSeries: false), .sameItem)
        // where to start was chosen: nothing is offered, of any profile
        XCTAssertEqual(FamilyResume.ownScope(requested: .none, fromBeginning: false, cardIsSeries: true), .none)
        XCTAssertEqual(FamilyResume.ownScope(requested: .series, fromBeginning: true, cardIsSeries: true), .none)
    }

    func testAReturnWithNoMarkIsItsOwnErrorAndAsksNothing() async {
        let transport = MockTransport { _ in .json("{}") }
        do {
            _ = try await client(transport).returnToOwnMark(OwnMarkReturn())
            XCTFail("nothing to go back to")
        } catch let error as OwnMarkError {
            XCTAssertEqual(error, .noMark)
        } catch {
            XCTFail("\(error)")
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    // MARK: a series page

    /// The Family watched E3–E5 on its own profile, which moved the member's series on; the member's own mark is
    /// E2 at 0:43. The page's button names it, and choosing it is one `POST` of the series, then E2 from 0:43.
    func testTheSeriesPageGoesBackToTheOwnMarkWithOnePost() async throws {
        let series = 30, e2 = 32
        let progress = PlaybackProgress(
            positionMs: 0, updatedAt: "2026-12-06T18:00:00.000Z",
            own: OwnMark(itemId: e2, season: 1, episode: 2, positionMs: 43000), viaFamily: FamilyRef(id: 9, name: "Family")
        )
        let back = try XCTUnwrap(OwnMarkReturn.library(progress, itemId: series, seriesId: series))
        XCTAssertEqual(fill(try russian("Back to My Mark %@"), [try ruPlace(back.place)]), "Вернуться к своей отметке С1, Э2 0:43")

        let transport = MockTransport { _ in .json(#"{"positionMs":43000,"durationMs":1500000,"updatedAt":"2026-12-06T18:01:00.000Z"}"#) }
        let start = try await client(transport).returnToOwnMark(back)
        XCTAssertEqual(start, .item(id: e2, positionSec: 43))
        XCTAssertEqual(transport.requests.map { "\($0.httpMethod ?? "") \($0.pathAndQuery)" }, ["POST /api/progress/\(series)/own"])
    }

    func testAFinishedOwnEpisodePlaysTheSeriesOn() async throws {
        let back = OwnMarkReturn(libraryItemId: 30, library: OwnMark(itemId: 32, season: 1, episode: 2, played: true), seriesId: 30)
        let start = try await client(MockTransport { _ in .json("{}") }).returnToOwnMark(back)
        XCTAssertEqual(start, .series(id: 30))
        let movie = OwnMarkReturn(libraryItemId: 19, library: OwnMark(itemId: 19, positionMs: 500_000, played: true))
        let again = try await client(MockTransport { _ in .json("{}") }).returnToOwnMark(movie)
        XCTAssertEqual(again, .item(id: 19, positionSec: 0), "a finished movie: from the start")
    }

    func testAFailedPostIsTheError() async throws {
        let back = OwnMarkReturn(libraryItemId: 30, library: OwnMark(itemId: 32, positionMs: 43000), seriesId: 30)
        let transport = MockTransport { _ in .json(#"{"error":"Не найдено"}"#, status: 404) }
        do {
            _ = try await client(transport).returnToOwnMark(back)
            XCTFail("a 404 is not a start")
        } catch let error as APIError {
            XCTAssertEqual(error.serverMessage, "Не найдено")
        }
    }

    // MARK: the addon's mark

    func testTheAddonsMarkIsAskedByTitle() async throws {
        let transport = MockTransport { _ in .json(String(decoding: try! Samples.data("addon-own.json"), as: UTF8.self)) }
        let target = WayTarget(kind: "series", tmdbId: 1399, inLibrary: false)
        let answer = try await client(transport).addonOwn(addon: "web1", target: target)
        XCTAssertEqual(transport.requests.first?.pathAndQuery, "/api/addons/web1/x/app/own?kind=series&tmdbId=1399")
        XCTAssertEqual(answer?.own, AddonPlace(season: 1, episode: 2, positionMs: 43000))
        XCTAssertNil(answer?.viaFamily)
        XCTAssertEqual(answer?.current, AddonPlace(season: 1, episode: 5, positionMs: 120_000))
        let back = try XCTUnwrap(OwnMarkReturn.addon(answer, addon: "web1", target: target))
        XCTAssertEqual(try ruPlace(back.place), "С1, Э2 0:43", "offered by `own`, whatever `viaFamily` says")
        XCTAssertNil(OwnMarkReturn.addon(AddonOwnAnswer(viaFamily: "Family"), addon: "web1", target: target), "no `own`: no button")

        let old = MockTransport { _ in .json(#"{"error":"Not found"}"#, status: 404) }
        let none = try await client(old).addonOwn(addon: "web1", target: target)
        XCTAssertNil(none, "an addon without the route keeps no marks")
    }

    func testOffTheLibraryTheAddonsMarkGoesBackThenItsWayRuns() async throws {
        let target = WayTarget(kind: "series", tmdbId: 1399, inLibrary: false)
        let back = OwnMarkReturn(addon: "web1", addonMark: AddonPlace(season: 1, episode: 2, positionMs: 43000), target: target)
        let transport = MockTransport { _ in .noContent }
        let start = try await client(transport).returnToOwnMark(back)
        XCTAssertEqual(start, .way(addon: "web1"))
        let sent = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertEqual(sent.httpMethod, "POST")
        XCTAssertEqual(sent.pathAndQuery, "/api/addons/web1/x/app/own")
        XCTAssertEqual(sent.bodyJSON?["kind"] as? String, "series")
        XCTAssertEqual(sent.bodyJSON?["tmdbId"] as? Int, 1399)
    }

    /// 409: nothing to go back to (not «the way is gone»): the server's words are shown.
    func testTheAddonsRefusalIsShownInItsWords() async throws {
        let target = WayTarget(kind: "movie", tmdbId: 603, inLibrary: false)
        let back = OwnMarkReturn(addon: "web1", addonMark: AddonPlace(positionMs: 43000), target: target)
        let transport = MockTransport { _ in .json(#"{"error":"Своего места здесь нет"}"#, status: 409) }
        do {
            _ = try await client(transport).returnToOwnMark(back)
            XCTFail("a refusal is not a start")
        } catch let error as APIError {
            XCTAssertEqual(error.statusCode, 409)
            XCTAssertEqual(error.serverMessage, "Своего места здесь нет")
        }
    }

    /// A library title the addons also play: both have rows the Family wrote, so both go back. An addon with no mark
    /// (409) changes nothing.
    func testALibraryTitleTheAddonsAlsoPlayGoesBackInBoth() async throws {
        let target = WayTarget(kind: "series", tmdbId: 1399, inLibrary: true)
        let back = OwnMarkReturn(
            libraryItemId: 30, library: OwnMark(itemId: 32, season: 1, episode: 2, positionMs: 43000), seriesId: 30,
            addons: ["web1", "web2"], target: target
        )
        let transport = MockTransport { request in
            if request.url?.path.contains("web2") == true { return .json(#"{"error":"Своего места здесь нет"}"#, status: 409) }
            return request.url?.path.hasPrefix("/api/progress") == true ? .json(#"{"positionMs":43000}"#) : .noContent
        }
        let start = try await client(transport).returnToOwnMark(back)
        XCTAssertEqual(start, .item(id: 32, positionSec: 43))
        let seen = Set(transport.requests.map { "\($0.httpMethod ?? "") \($0.pathAndQuery)" })
        XCTAssertEqual(seen, ["POST /api/progress/30/own", "POST /api/addons/web1/x/app/own", "POST /api/addons/web2/x/app/own"])
        XCTAssertEqual(transport.requests.first?.pathAndQuery, "/api/progress/30/own", "the library first")
    }
}
