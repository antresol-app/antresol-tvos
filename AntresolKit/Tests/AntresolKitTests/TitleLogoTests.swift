import Foundation
import XCTest
@testable import AntresolKit

/// A title's logo (`logo`): on every card, on the item's and the title's page data. The server sends it only
/// when its text is in the viewer's language (or it has none), else `""`, and the app draws the title as words.
final class TitleLogoTests: XCTestCase {
    func testACardCarriesItsLogoAndTheWordsFallbackIsEmpty() throws {
        let home = try JSONDecoder().decode(HomeResponse.self, from: Data(#"""
        {"hero":[{"id":1,"kind":"movie","title":"With","logo":"/api/images/local/1/logo"},
                 {"id":2,"kind":"movie","title":"Other language","logo":""},
                 {"id":3,"kind":"movie","title":"Never sent"}],
         "shelves":[{"id":"continue","title":"C","cards":[{"id":1,"kind":"movie","title":"With","logo":"/api/images/local/1/logo"}]}]}
        """#.utf8))
        XCTAssertEqual(home.hero.map(\.logo), ["/api/images/local/1/logo", "", ""])
        XCTAssertEqual(home.shelves[0].cards[0].logo, "/api/images/local/1/logo")
        // a logo survives what the app does to cards on the way to the hero
        XCTAssertEqual(home.openable.hero.first?.logo, "/api/images/local/1/logo")
        XCTAssertEqual(home.withoutBooks.hero.first?.logo, "/api/images/local/1/logo")
    }

    func testAnItemsPageDataCarriesItsLogo() throws {
        let detail = try JSONDecoder().decode(ItemDetail.self, from: Data(#"""
        {"id":19,"kind":"movie","title":"Big Buck Demo","logo":"/api/images/local/19/logo","poster":"/p","backdrop":"/b"}
        """#.utf8))
        XCTAssertEqual(detail.logo, "/api/images/local/19/logo")
        XCTAssertEqual(detail.card.logo, "/api/images/local/19/logo")
        let none = try JSONDecoder().decode(ItemDetail.self, from: Data(#"{"id":19,"kind":"movie","title":"T","logo":""}"#.utf8))
        XCTAssertEqual(none.logo, "")
    }

    func testATitleOffTheLibraryCarriesItsLogo() throws {
        let with = try JSONDecoder().decode(TitleInfo.self, from: Data(#"""
        {"tmdbId":603,"kind":"movie","title":"T","logo":"/api/images/abc.png","poster":"/p","backdrop":"/b"}
        """#.utf8))
        XCTAssertEqual(with.logo, "/api/images/abc.png")
        // an older server sends none, and a logo in another language comes as ""
        XCTAssertEqual(try JSONDecoder().decode(TitleInfo.self, from: Data(#"{"tmdbId":603,"kind":"movie","title":"T"}"#.utf8)).logo, "")
        XCTAssertEqual(try JSONDecoder().decode(TitleInfo.self, from: Data(#"{"tmdbId":603,"kind":"movie","title":"T","logo":""}"#.utf8)).logo, "")
        XCTAssertEqual(try Samples.decode(TitleInfo.self, "title-info.json").logo, "", "the recorded sample has none")
    }

    func testALogoIsAskedForWholeNeverAsASizedCopy() throws {
        // the server's smaller copies are JPEGs, which would put a transparent logo on a black box
        let urls = ServerURLs(baseURL: URL(string: "http://tv.test:8420")!)
        XCTAssertEqual(urls.image("/api/images/local/19/logo")?.absoluteString, "http://tv.test:8420/api/images/local/19/logo")
        XCTAssertEqual(urls.image("")?.absoluteString, nil, "no logo, no URL")
    }
}
