import XCTest
@testable import AntresolKit

final class ScrubTargetTests: XCTestCase {
    func testPressesAddUpOnOneSong() {
        var target = ScrubTarget()
        let song = UUID()
        XCTAssertNil(target.value(for: song))
        XCTAssertEqual(target.nudge(by: 10, song: song, position: 100, duration: 200), 110)
        XCTAssertEqual(target.nudge(by: 10, song: song, position: 101, duration: 200), 120)
        XCTAssertEqual(target.value(for: song), 120)
        XCTAssertEqual(target.nudge(by: 100, song: song, position: 101, duration: 200), 199)
    }

    func testAPressOnTheNextSongStartsFromItsOwnPosition() {
        var target = ScrubTarget()
        let first = UUID(), second = UUID()
        _ = target.nudge(by: 10, song: first, position: 170, duration: 200)
        XCTAssertNil(target.value(for: second), "the old song's target is shown on the new one")
        XCTAssertEqual(target.nudge(by: 10, song: second, position: 1, duration: 200), 11)
    }
}

/// The music player's button says «Слушать» in Russian: `Play` is the video's «Смотреть».
final class MusicPlayWordTests: XCTestCase {
    private static let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("AntresolTV")

    func testNowPlayingAsksForTheMusicsWord() throws {
        let russian = try String(contentsOf: Self.app.appendingPathComponent("Resources/ru.lproj/Localizable.strings"), encoding: .utf8)
        XCTAssertTrue(russian.contains("\n\"Listen\" = \"Слушать\";\n"))
        let folder = Self.app.appendingPathComponent("Audio")
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where name.hasSuffix(".swift") {
            let text = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            XCTAssertFalse(text.contains("\"Play\""), "\(name) shows the video's word for «Play»")
        }
    }
}
