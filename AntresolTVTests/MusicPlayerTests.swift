import AVFoundation
import AntresolKit
import XCTest
@testable import AntresolTV

/// The music player against the mock's second port: songs that do not open, the end of the queue, seeks.
extension PlayerModelTests {
    func testASongThatDoesNotOpenInTheMiddleOfTheQueueIsSkipped() async throws {
        _ = try await mock("POST", "/mock/broken-track/2")
        let audio = try music()
        defer { audio.shutdown() }
        audio.play(tracks: songs(1, 2, 3))
        try await playing(audio, 1)
        audio.seek(to: 18.5)
        try await playing(audio, 3)
    }

    func testASongWhoseOwnFileDoesNotOpenPlaysAsAAC() async throws {
        _ = try await mock("POST", "/mock/bad-original/5")
        let audio = try music()
        defer { audio.shutdown() }
        audio.play(tracks: songs(5))
        try await playing(audio, 5)
        let asked = try await events().filter { $0["path"] as? String == "/api/tracks/5/stream" }
        XCTAssertTrue(asked.contains { ($0["query"] as? String)?.contains("format=aac") == true })
    }

    func testASongThatFailedBothWaysIsAskedForAsItIsAgain() async throws {
        _ = try await mock("POST", "/mock/broken-track/2")
        let audio = try music()
        defer { audio.shutdown() }
        audio.play(tracks: songs(2))
        try await wait("both tries to fail") { audio.notice != nil && !audio.isPlaying }
        let asked = try await queries(of: 2)
        XCTAssertTrue(asked.contains { $0.contains("format=aac") }, "\(asked)")

        // the server is well again
        _ = try await mock("POST", "/mock/reset")
        audio.play(tracks: songs(2))
        try await playing(audio, 2)
        let again = try await queries(of: 2)
        XCTAssertFalse(again.contains { $0.contains("format=aac") }, "\(again)")
    }

    func testASongPausedWhileItFailsStartsNothing() async throws {
        _ = try await mock("POST", "/mock/broken-track/2")
        let audio = try music()
        defer { audio.shutdown() }
        audio.play(tracks: songs(2, 3))
        // as soon as the song is loaded, before it has failed
        let deadline = Date().addingTimeInterval(10)
        while audio.player.currentItem == nil, Date() < deadline { try await Task.sleep(for: .milliseconds(1)) }
        audio.pause()
        XCTAssertEqual(audio.currentTrack?.id, 2)
        try await wait("the next song") { audio.currentTrack?.id == 3 && audio.player.currentItem?.status == .readyToPlay }
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(audio.player.rate, 0, "the song after the failed one started")
        XCTAssertFalse(audio.isPlaying)
    }

    /// «Play» after the stall notice while the server is still away: the song and the place stay.
    func testPlayWithTheServerStillAwayKeepsTheSongAndThePlace() async throws {
        _ = try await mock("POST", "/mock/silent-track/30")
        let audio = try music()
        defer { audio.shutdown() }
        audio.stallTimeout = .seconds(3)
        audio.play(tracks: songs(30, 31, 32))
        try await wait("the stall to be told") { audio.notice != nil && !audio.isPlaying && !audio.isBuffering }
        let at = audio.position
        XCTAssertGreaterThan(at, 1)

        for id in 30...32 { _ = try await mock("POST", "/mock/broken-track/\(id)") }
        let asked = try await queries(of: 30).count
        audio.togglePlayPause()
        try await wait("the song to be asked for") { try await queries(of: 30).count > asked }
        try await Task.sleep(for: .seconds(3))
        XCTAssertEqual(audio.currentTrack?.id, 30)
        XCTAssertEqual(audio.position, at, accuracy: 0.1)
        XCTAssertFalse(audio.isPlaying)
        XCTAssertNotNil(audio.notice)

        _ = try await mock("POST", "/mock/reset")
        audio.togglePlayPause()
        try await wait("the song to go on") { audio.currentTrack?.id == 30 && audio.isPlaying && audio.position > at + 1 }
        let plays = try await count("POST", "/api/music/plays")
        XCTAssertEqual(plays, 0)
    }

    /// The same for an original file, which a failure first asks for as AAC.
    func testAnOriginalFileThatDoesNotOpenAfterAStallKeepsThePlace() async throws {
        let audio = try music()
        defer { audio.shutdown() }
        // given up at once, before it has opened; the last song, so the queue has nothing to go on to
        audio.stallTimeout = .milliseconds(1)
        audio.play(tracks: songs(39, 40), startAt: 1)
        try await wait("the stall") { audio.notice != nil && !audio.isPlaying && audio.player.currentItem == nil }
        audio.stallTimeout = .seconds(30)
        _ = try await mock("POST", "/mock/broken-track/40")

        audio.seek(to: 8)
        try await wait("both tries") { try await queries(of: 40).contains { $0.contains("format=aac") } }
        try await Task.sleep(for: .seconds(3))
        XCTAssertEqual(audio.currentTrack?.id, 40)
        XCTAssertEqual(audio.position, 8, accuracy: 0.1)
        XCTAssertFalse(audio.isPlaying)

        _ = try await mock("POST", "/mock/reset")
        audio.togglePlayPause()
        try await wait("the song to go on") { audio.currentTrack?.id == 40 && audio.isPlaying && audio.position > 9 }
    }

    func testSongsThatDoNotOpenStopTheMusic() async throws {
        for id in 6...9 { _ = try await mock("POST", "/mock/broken-track/\(id)") }
        let audio = try music()
        defer { audio.shutdown() }
        audio.play(tracks: songs(6, 7, 8, 9))
        try await wait("the music to stop at the third") {
            audio.currentTrack?.id == 8 && !audio.isPlaying && audio.notice != nil
        }
    }

    func testASongThatStopsComingIsGivenUpWithANotice() async throws {
        _ = try await mock("POST", "/mock/silent-track/30")
        let audio = try music()
        defer { audio.shutdown() }
        audio.stallTimeout = .seconds(3)
        audio.play(tracks: songs(30))
        try await wait("the stall to be told") { audio.notice != nil && !audio.isPlaying && !audio.isBuffering }
        let at = audio.position
        XCTAssertGreaterThan(at, 1)

        _ = try await mock("POST", "/mock/reset")
        audio.togglePlayPause()
        try await wait("the song to go on") { audio.isPlaying && audio.position > at + 1 }
    }

    /// A song that never fails and never plays is passed like a failed one.
    func testASongThatNeverStartsComingIsSkipped() async throws {
        _ = try await mock("POST", "/mock/mute-track/30")
        let audio = try music()
        defer { audio.shutdown() }
        audio.stallTimeout = .seconds(3)
        audio.play(tracks: songs(30, 31))
        try await playing(audio, 31)
    }

    func testSongsThatNeverStartComingStopTheMusic() async throws {
        for id in 30...33 { _ = try await mock("POST", "/mock/mute-track/\(id)") }
        let audio = try music()
        defer { audio.shutdown() }
        audio.stallTimeout = .seconds(3)
        audio.play(tracks: songs(30, 31, 32, 33))
        try await wait("the music to stop at the third") {
            audio.currentTrack?.id == 32 && !audio.isPlaying && !audio.isBuffering && audio.notice != nil && audio.player.currentItem == nil
        }
        try await Task.sleep(for: .seconds(5))
        XCTAssertEqual(audio.currentTrack?.id, 32)
    }

    func testTheEndOfTheQueueRestsAndGoesOnFromThere() async throws {
        let audio = try music()
        defer { audio.shutdown() }
        audio.play(tracks: songs(1, 2), startAt: 1)
        try await playing(audio, 2)
        try await end(audio)
        XCTAssertFalse(audio.isBuffering)
        XCTAssertEqual(audio.player.timeControlStatus, .paused)

        audio.previous()
        try await playing(audio, 2)
        try await end(audio)

        audio.addToQueue(songs(3))
        try await playing(audio, 3)
        try await end(audio)

        audio.playNext(songs(4))
        try await playing(audio, 4)
    }

    func testASeekInAPausedTranscodedSongLeavesItPaused() async throws {
        let audio = try music()
        defer { audio.shutdown() }
        audio.play(tracks: songs(17))
        try await playing(audio, 17)
        audio.pause()
        try await wait("the pause") { audio.player.timeControlStatus == .paused && !audio.isPlaying }
        let old = audio.player.currentItem
        audio.seek(to: 10)
        try await wait("the stream from there") {
            audio.player.currentItem !== old && audio.player.currentItem?.status == .readyToPlay
        }
        XCTAssertEqual(audio.player.rate, 0, "the paused song started")
    }

    func testASeekDoesNotCountATranscodedSongAgain() async throws {
        let audio = try music()
        defer { audio.shutdown() }
        audio.play(tracks: [Track(id: 17, title: "Song 17", durationMs: 4000)])
        try await wait("the play to be counted") { try await count("POST", "/api/music/plays") == 1 }
        let old = audio.player.currentItem
        audio.seek(to: 1)
        try await wait("the stream from there") {
            audio.player.currentItem !== old && audio.player.currentItem?.status == .readyToPlay
        }
        // twice the two seconds a new count would take
        try await wait("more of the song") { audio.position > 5 }
        let plays = try await count("POST", "/api/music/plays")
        XCTAssertEqual(plays, 1)
    }

    func testAScrubMadeOnOneSongDoesNotMoveTheNext() async throws {
        let audio = try music()
        defer { audio.shutdown() }
        audio.play(tracks: songs(1, 2))
        try await playing(audio, 1)
        let first = try XCTUnwrap(audio.queue.current?.id)
        audio.next()
        try await playing(audio, 2)
        audio.seek(to: 15, in: first)
        XCTAssertLessThan(audio.position, 10)
    }

    func testARemoteCommandDoesNotStartTheMusicOverAVideo() async throws {
        let audio = try music()
        defer { audio.shutdown() }
        audio.play(tracks: songs(1))
        try await playing(audio, 1)
        audio.pause()
        let cover = UUID()
        coordinator.coverAppeared(cover)
        XCTAssertFalse(audio.remoteCommand { $0.resume() })
        XCTAssertEqual(audio.player.rate, 0)
        coordinator.coverDisappeared(cover)
        XCTAssertTrue(audio.remoteCommand { $0.resume() })
        try await playing(audio, 1)
    }

    // MARK: - Helpers

    private func music() throws -> AudioPlayer {
        let audio = AudioPlayer()
        audio.player.isMuted = true
        let client = try XCTUnwrap(appState.client)
        audio.attach(to: appState, mediaKeys: coordinator.mediaKeyStore(for: client))
        return audio
    }

    /// The queries the song's stream was asked with, since the last reset.
    private func queries(of id: Int) async throws -> [String] {
        try await events().filter { $0["path"] as? String == "/api/tracks/\(id)/stream" }.compactMap { $0["query"] as? String }
    }

    /// Songs of the mock's one 20 s file.
    private func songs(_ ids: Int...) -> [Track] {
        ids.map { Track(id: $0, title: "Song \($0)", durationMs: 20_000) }
    }

    private func playing(_ audio: AudioPlayer, _ id: Int) async throws {
        try await wait("song \(id) to play") {
            audio.currentTrack?.id == id && audio.isPlaying && audio.player.currentItem?.status == .readyToPlay
                && audio.player.timeControlStatus == .playing && audio.position > 0.3 && audio.position < 17
        }
    }

    /// Plays the last song of the queue out.
    private func end(_ audio: AudioPlayer) async throws {
        audio.seek(to: 18.5)
        try await wait("the end of the queue") { !audio.isPlaying && audio.position == audio.durationSec }
    }
}
