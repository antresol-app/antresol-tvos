import XCTest
@testable import AntresolKit

final class CleanedSwitchTests: XCTestCase {
    private let audio = [
        AudioTrack(index: 1, codec: "eac3", lang: "eng", title: "", channels: 6),
        AudioTrack(index: 2, codec: "eac3", lang: "rus", title: "LostFilm", channels: 6),
        AudioTrack(index: 2000, codec: "eac3", lang: "rus", title: "LostFilm", channels: 6, kind: "cleaned", cleanedFrom: 2),
    ]

    func testOffTheSwitchTurnsToTheCleanedVersion() {
        let s = CleanedSwitch(audio: audio, audioIndex: 2)
        XCTAssertEqual(s.rows.map(\.track.index), [1, 2])
        XCTAssertEqual(s.rows.map(\.checked), [false, true])
        XCTAssertEqual(s.toggle?.on, false)
        XCTAssertEqual(s.toggle?.target, 2000)
    }

    func testOnTheVoiceStaysChosenAndTheSwitchTurnsBack() {
        let s = CleanedSwitch(audio: audio, audioIndex: 2000)
        XCTAssertEqual(s.rows.map(\.checked), [false, true])
        XCTAssertEqual(s.rows.map(\.plays), [1, 2000])
        XCTAssertEqual(s.toggle?.on, true)
        XCTAssertEqual(s.toggle?.target, 2)
    }

    func testNoSwitchOnTheOriginal() {
        XCTAssertNil(CleanedSwitch(audio: audio, audioIndex: 1).toggle)
    }

    func testACleanedTrackWithoutItsSourceStaysARow() {
        let lone = [audio[0], AudioTrack(index: 2000, codec: "eac3", lang: "rus", title: "LostFilm", channels: 6, kind: "cleaned", cleanedFrom: 9)]
        XCTAssertEqual(CleanedSwitch(audio: lone, audioIndex: 1).rows.map(\.track.index), [1, 2000])
    }

    /// «Enhance Dialogue» makes an Audio menu even with a single track.
    func testTheDialogueSwitchShowsTheMenuWithOneTrack() {
        let one = CleanedSwitch(audio: [audio[0]], audioIndex: audio[0].index)
        XCTAssertFalse(one.showsMenu(dialogue: nil))
        XCTAssertTrue(one.showsMenu(dialogue: PlayDialogue(on: false, state: "off")))
        XCTAssertEqual(one.rows.count, 1)
        XCTAssertTrue(CleanedSwitch(audio: audio, audioIndex: 2).showsMenu(dialogue: nil))
    }

    func testThePlayRequestCarriesEnhanceDialogue() throws {
        func body(_ value: String?) throws -> [String: Any] {
            let data = try APIClient.encoder.encode(PlayRequest(caps: .appleTV(), enhanceDialogue: value))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        for value in ["auto", "on", "off"] {
            XCTAssertEqual(try body(value)["enhanceDialogue"] as? String, value)
        }
        XCTAssertNil(try body(nil)["enhanceDialogue"])
    }

    func testThePlayAnswerWithWithoutAndWithAnUnknownDialogue() throws {
        func play(_ extra: String) throws -> PlayResponse {
            try APIClient.decoder.decode(PlayResponse.self, from: Data(#"{"mode":"direct","url":"/x"\#(extra)}"#.utf8))
        }
        XCTAssertNil(try play("").dialogue)
        XCTAssertEqual(try play(#","dialogue":{"on":true,"state":"preparing"}"#).dialogue?.isPreparing, true)
        XCTAssertEqual(try play(#","dialogue":{"on":false,"state":"off"}"#).dialogue?.isPreparing, false)
        let newer = try play(#","dialogue":{"on":true,"state":"someday"}"#).dialogue
        XCTAssertEqual(newer, PlayDialogue(on: true, state: "someday"))
        XCTAssertEqual(newer?.isPreparing, false)
        XCTAssertNil(try play(#","dialogue":{"on":"?"}"#).dialogue)
    }
}
