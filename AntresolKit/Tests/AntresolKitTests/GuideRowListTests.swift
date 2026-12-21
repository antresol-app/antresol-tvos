import XCTest
@testable import AntresolKit

final class GuideRowListTests: XCTestCase {
    private func row(_ id: Int, _ programs: [String]) -> ChannelEPG {
        ChannelEPG(id: id, number: id, name: "\(id)", programs: programs.map {
            ChannelProgram(id: $0, itemId: 1, title: $0, start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 60))
        })
    }

    func testAFocusKeyFindsItsRowAndProgramme() {
        let list = GuideRowList([row(5, ["a", "b"]), row(9, ["b"]), row(2, [])])
        XCTAssertEqual(list.ids, [5, 9, 2])
        XCTAssertEqual(list.index(ofChannel: 9), 1)
        // Two channels of one guide source have the same programme keys: the channel tells them apart.
        let found = list.locate(GuideFocus(channelId: 9, programKey: "b"))
        XCTAssertEqual(found?.row, 1)
        XCTAssertEqual(found?.program?.title, "b")
        // A row without programmes has a place to stand too.
        XCTAssertEqual(list.locate(GuideFocus(channelId: 2, programKey: nil))?.row, 2)
        XCTAssertNil(list.locate(GuideFocus(channelId: 2, programKey: nil))?.program)
        // Gone: the programme, the channel, or no focus at all.
        XCTAssertNil(list.locate(GuideFocus(channelId: 9, programKey: "a")))
        XCTAssertNil(list.locate(GuideFocus(channelId: 7, programKey: "a")))
        XCTAssertNil(list.locate(nil))
    }
}
