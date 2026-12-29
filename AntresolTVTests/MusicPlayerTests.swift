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
