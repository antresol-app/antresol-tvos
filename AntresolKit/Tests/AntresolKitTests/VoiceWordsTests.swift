import AntresolKit
import XCTest

final class VoiceWordsTests: XCTestCase {
    func testAWordForTheKindNamesNobody() {
        for word in ["Озвучка", " дубляж ", "Многоголосый", "ДУБЛИРОВАННЫЙ"] { XCTAssertTrue(VoiceWords.sayNothing(word), word) }
    }

    func testANameStays() {
        for name in ["Северный ветер", "North Wind", "Дубляж (лицензия)", ""] { XCTAssertFalse(VoiceWords.sayNothing(name), name) }
    }
}
