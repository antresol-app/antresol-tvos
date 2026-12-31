import AVFoundation
import AntresolKit
import Foundation
import Observation

/// The app-wide music player.
///
/// One `AVQueuePlayer` plays the current item with the next one queued behind it, so
/// songs follow each other without a gap. Stream URLs carry the media key, so the player
/// needs no headers. The source file is played as is when AVPlayer decodes it (AAC, MP3,
/// ALAC, FLAC); anything else is transcoded by the server, and such a stream is seeked by
/// reloading it with `t=` (§7.3).
///
/// Each song is scrobbled once (`POST /api/music/plays`). The lock-screen style Now
/// Playing info and the remote commands are kept in sync by `NowPlayingCenter`.
@MainActor
@Observable
final class AudioPlayer {
    /// A song in the queue.
    struct Item: Hashable, Sendable {
        let track: Track

        var title: String { track.title }
        var artist: String { track.artist }
        var album: String { track.album }
        var artwork: String { track.cover }
        var durationMs: Int { track.durationMs }
    }

    // MARK: Observable state

    private(set) var queue = PlayQueue<Item>()
    /// Playing, or waiting for data in order to play.
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    /// Seconds into the current item.
    private(set) var position: Double = 0
    /// A short message about a failed song or a failed request, shown on Now Playing.
    var notice: String? { timedNotice.message }
    /// Stars changed in this session, by track id (the queue keeps the tracks as loaded).
    private(set) var starredTracks: [Int: Bool] = [:]
    /// Incremented when Now Playing should come up (a new queue was started).
    private(set) var presentationRequests = 0

    var hasContent: Bool { !queue.isEmpty }
    var current: Item? { queue.current?.element }
    var currentTrack: Track? { current?.track }

    var durationSec: Double {
        Double(current?.durationMs ?? 0) / 1000
    }

    /// The signed-in profile's API client.
    var client: APIClient? { appState?.client }

    func isStarred(_ track: Track) -> Bool {
        starredTracks[track.id] ?? track.starred
    }

    // MARK: Engine

    @ObservationIgnored let player = AVQueuePlayer()
    @ObservationIgnored private weak var appState: AppState?
    @ObservationIgnored private var mediaKeys: MediaKeyStore?
    @ObservationIgnored private var mediaKey: String?
    /// The AVPlayerItems in the player, with what they play.
    @ObservationIgnored private var loaded: [ObjectIdentifier: LoadedItem] = [:]
    /// Whether a track id's stream is transcoded (learned from the response headers).
    @ObservationIgnored private var transcodedStreams: [Int: Bool] = [:]
    @ObservationIgnored private var scrobble: ScrobbleTracker?
    @ObservationIgnored private var pendingSeek: Double?
    /// The queue entry whose stream was asked for again for a held seek (`HeldSongSeek`).
    @ObservationIgnored private var heldSeekReload: UUID?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var observers: [NSKeyValueObservation] = []
    @ObservationIgnored private var itemObservers: [ObjectIdentifier: [NSKeyValueObservation]] = [:]
    @ObservationIgnored private let timedNotice = TimedNotice()
    /// Queues the rest of a paged song list behind the current queue (`play(tracks:startAt:continuing:)`).
    @ObservationIgnored private var queueFill: Task<Void, Never>?
    @ObservationIgnored private var nowPlaying: NowPlayingCenter!
    /// Items that failed in a row; playback stops instead of cycling a failing queue.
    @ObservationIgnored private var consecutiveFailures = 0
    /// The item taken as the one playing. The queue player drops an item that failed before its status is told,
    /// so what failed is decided by this, not by `player.currentItem`.
    @ObservationIgnored private var playingItem: AVPlayerItem?
    /// Songs whose stream as it is did not open: asked for as AAC from then on, unless that failed too.
    @ObservationIgnored private var forcedAAC: Set<Int> = []
    /// What was last asked for, play or pause: a stream loaded again (a seek, a retry) keeps to it.
    @ObservationIgnored private var wantsPlayback = false
    /// The last song of the queue played to its end.
    @ObservationIgnored private var isFinished = false
    /// The stream stopped coming inside the song and was let go: «play» goes on from the same place. It stays so
    /// until the song opens again (or another play starts).
    @ObservationIgnored private var isInterrupted = false
    /// The song on screen has been heard since it was started (a seek or a retry of its stream keeps this).
    @ObservationIgnored private var wasHeard = false
    @ObservationIgnored private var stallWatch: Task<Void, Never>?
    /// How long a song may wait for data before it is given up (a short drop mends itself well within it).
    @ObservationIgnored var stallTimeout: Duration = .seconds(30)

    private static let maxConsecutiveFailures = 3

    /// A player item and what it plays.
    private struct LoadedItem {
        let entryId: UUID
        /// The `t` the stream was requested with: the player's 0 is this item position.
        let offset: Double
        /// Known once the stream's headers were seen; a transcoded stream cannot seek.
        var transcoded: Bool
        /// The stream asked for FLAC as is; a failure is retried transcoded.
        let acceptsFLAC: Bool
    }

    init() {
        player.actionAtItemEnd = .advance
        observers = [
            player.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.currentItemChanged() }
            },
            player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.timeControlChanged() }
            },
        ]
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        nowPlaying = NowPlayingCenter(player: self)
    }

    /// Connects the player to the signed-in profile.
    func attach(to appState: AppState, mediaKeys: MediaKeyStore) {
        self.appState = appState
        self.mediaKeys = mediaKeys
    }

    // MARK: - Starting playback

    /// Plays songs from `index`, optionally shuffled (the chosen song still plays first
    /// unless `index` is nil, which shuffles everything).
    func play(tracks: [Track], startAt index: Int? = 0, shuffled: Bool = false) {
        startMusic(tracks, at: index, shuffled: shuffled)
    }

    /// Plays songs from `index` and then queues the rest of their list (e.g. the whole song
    /// library) page by page in the background, in list order. A page that keeps failing
    /// ends the queue there with a notice.
    func play(tracks: [Track], startAt index: Int, continuing rest: RemainingPages<Track>) {
        guard let starting = startMusic(tracks, at: index, shuffled: false), !rest.isEmpty else { return }
        queueFill = Task { [weak self] in
            await starting.value
            do {
                try await rest.run { batch in
                    guard let self, !Task.isCancelled, self.hasContent else { return false }
                    self.queue.extend(with: batch.map(Item.init(track:)))
                    self.refreshUpcoming()
                    return true
                }
            } catch {
                guard let self, !Task.isCancelled, !(error is CancellationError) else { return }
                // A 401 also asks `/api/me` (the picker follows only when that is 401 too).
                if self.appState?.message(for: error) != nil {
                    self.showNotice(String(localized: "Some songs couldn’t be added to the queue.", bundle: .localized))
                }
            }
        }
    }

    @discardableResult
    private func startMusic(_ tracks: [Track], at index: Int?, shuffled: Bool) -> Task<Void, Never>? {
        let items = tracks.map(Item.init(track:))
        guard !items.isEmpty else { return nil }
        queueFill?.cancel()
        var newQueue = PlayQueue(items, startAt: index ?? Int.random(in: 0..<items.count))
        newQueue.repeatMode = queue.repeatMode
        if shuffled { newQueue.setShuffle(true) }
        return Task { await start(newQueue) }
    }

    /// Adds songs right after the current one, or plays them when nothing is playing.
    func playNext(_ tracks: [Track]) {
        guard hasContent, let current = queue.currentIndex else { return play(tracks: tracks) }
        queue.insertNext(tracks.map(Item.init(track:)))
        if isFinished, !tracks.isEmpty { return start(entryAt: current + 1) }
        refreshUpcoming()
        showNotice(String(localized: "Playing next", bundle: .localized))
    }

    /// Adds songs to the end of the queue, or plays them when nothing is playing.
    func addToQueue(_ tracks: [Track]) {
        guard hasContent else { return play(tracks: tracks) }
        let first = queue.count
        queue.append(contentsOf: tracks.map(Item.init(track:)))
        if isFinished, !tracks.isEmpty { return start(entryAt: first) }
        refreshUpcoming()
        showNotice(String(localized: "Added to queue", bundle: .localized))
    }

    /// Removes an upcoming song from the queue.
    func remove(entry id: UUID) {
        queue.remove(entry: id)
        refreshUpcoming()
    }

    // MARK: - Transport

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    func resume() {
        guard hasContent else { return }
        consecutiveFailures = 0
        wantsPlayback = true
        activateSession()
        if player.currentItem == nil, queue.currentIndex != nil {
            // Nothing is loaded: the queue ran out (the song starts over), or the stream stopped coming.
            reopen(at: isInterrupted ? position : 0)
            return
        }
        player.playImmediately(atRate: 1)
    }

    func pause() {
        wantsPlayback = false
        player.pause()
    }

    /// Stops playback and empties the player.
    func stop() {
        queueFill?.cancel()
        wantsPlayback = false
        isFinished = false
        isInterrupted = false
        emptyPlayer()
        queue = PlayQueue()
        position = 0
        scrobble = nil
        nowPlaying.clear()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Stops playback and releases the player's observers and remote-command handlers.
    /// Call when the signed-in shell goes away; the player is not used afterwards.
    func shutdown() {
        stop()
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        observers.forEach { $0.invalidate() }
        observers = []
        timedNotice.clear()
        nowPlaying.invalidate()
    }

    func next() {
        guard let index = queue.nextIndex else { return }
        start(entryAt: index)
    }

    /// Previous song, or the start of this one after 3 s.
    func previous() {
        if position > 3 || queue.previousIndex == nil {
            seek(to: 0)
        } else if let index = queue.previousIndex {
            start(entryAt: index)
        }
    }

    /// Jumps to an entry of the queue.
    func play(entry id: UUID) {
        guard let index = queue.items.firstIndex(where: { $0.id == id }) else { return }
        start(entryAt: index)
    }

    func setShuffle(_ on: Bool) {
        queue.setShuffle(on)
        refreshUpcoming()
    }

    func cycleRepeat() {
        queue.repeatMode = queue.repeatMode.next
        refreshUpcoming()
    }

    func toggleStar(_ track: Track) {
        let starred = !isStarred(track)
        starredTracks[track.id] = starred
        guard let client = appState?.client else { return }
        Task {
            do {
                try await client.setStarred(itemId: track.id, starred)
            } catch {
                starredTracks[track.id] = !starred
                if let message = appState?.message(for: error) { showNotice(message) }
            }
        }
    }

    /// Carries out a system remote command for the music; false when there is no music, or a video has
    /// the screen (the commands stay registered under it, and «play» would start the music over it).
    func remoteCommand(_ action: (AudioPlayer) -> Void) -> Bool {
        guard hasContent, !PlaybackCoordinator.videoHasScreen else { return false }
        action(self)
        return true
    }

    // MARK: - Seeking

    /// Seeks inside the current item: natively for original files, by reloading the
    /// stream at `t` for transcoded ones. A seek made for another entry (`entry`) than the
    /// current one is dropped.
    func seek(to seconds: Double, in entry: UUID? = nil) {
        if let entry, entry != queue.current?.id { return }
        let target = max(0, seconds)
        guard let playerItem = player.currentItem, let info = loaded[ObjectIdentifier(playerItem)] else {
            // Nothing is loaded (the queue ran out, or the stream stopped coming): the song again, from there.
            if player.currentItem == nil, queue.currentIndex != nil {
                position = target
                reopen(at: target)
            }
            return
        }
        position = target
        scrobble?.resetPosition()
        let plan = SongSeek.plan(
            knownTranscoded: info.transcoded, isReady: playerItem.status == .readyToPlay,
            hasSeekableRanges: !playerItem.seekableTimeRanges.isEmpty
        )
        switch plan {
        case .native:
            player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            nowPlaying.update()
        case .hold:
            // Decided when the item is ready (`statusChanged`).
            pendingSeek = target
            nowPlaying.update()
        case .reload:
            guard let index = queue.currentIndex else { return }
            wantsPlayback = player.timeControlStatus != .paused
            Task { await load(index: index, at: target, reloading: true) }
        }
    }

    // MARK: - Loading

    private func start(_ newQueue: PlayQueue<Item>) async {
        consecutiveFailures = 0
        queue = newQueue
        timedNotice.clear()
        presentationRequests += 1
        guard let index = queue.currentIndex else { return }
        await load(index: index, at: 0)
    }

    private func start(entryAt index: Int, keepingWish: Bool = false) {
        Task { await load(index: index, at: 0, keepingWish: keepingWish) }
    }

    /// The current song again when the player holds nothing. After a stall it is still the same play.
    private func reopen(at offset: Double) {
        guard let index = queue.currentIndex else { return }
        consecutiveFailures = 0
        let samePlay = isInterrupted
        Task { await load(index: index, at: offset, reloading: samePlay) }
    }

    /// Makes the queue entry at `index` the current item, starting at `offset` seconds. `reloading`: the same
    /// play of the same song with its stream asked for again (a seek, the AAC instead), which keeps the play
    /// counter and a pause. `keepingWish`: the queue moves past a song that failed, playing or paused as last asked.
    private func load(index: Int, at offset: Double, reloading: Bool = false, keepingWish: Bool = false) async {
        guard let entry = queue.move(to: index) else { return }
        if !reloading {
            if !keepingWish { wantsPlayback = true }
            isInterrupted = false
        }
        isFinished = false
        // Without any key the stream would only answer 401.
        guard await refreshMediaKey() || mediaKey != nil else { return }
        // From the beginning both kinds of stream have the same address, so a song not
        // seen before starts at once and its kind is learned beside it, as for the queued
        // next song. Only a start inside the song has to know first.
        let known = knownTranscoding(entry.element)
        let isTranscoded: Bool
        if let known {
            isTranscoded = known
        } else if offset > 0 {
            isTranscoded = await transcoding(entry.element)
        } else {
            isTranscoded = false
        }
        guard queue.current?.id == entry.id else { return }
        guard let playerItem = makePlayerItem(for: entry, offset: offset, transcoded: isTranscoded) else { return }
        emptyPlayer()
        register(playerItem, entry: entry, offset: isTranscoded ? offset : 0, transcoded: isTranscoded)
        playingItem = playerItem
        player.insert(playerItem, after: nil)
        if known == nil, offset <= 0 {
            // Learn it before anyone seeks in the song.
            // (For this entry's item only: by the time the answer comes the item may be
            // gone and another song's item may live at its address.)
            let id = ObjectIdentifier(playerItem)
            Task {
                let transcoded = await transcoding(entry.element)
                if loaded[id]?.entryId == entry.id { loaded[id]?.transcoded = transcoded }
            }
        }
        pendingSeek = (!isTranscoded && offset > 0) ? offset : nil
        position = offset
        if reloading {
            scrobble?.resetPosition()
            nowPlaying.update()
        } else {
            startedItem(entry)
        }
        activateSession()
        if wantsPlayback {
            player.playImmediately(atRate: 1)
        } else {
            player.pause()
        }
        refreshUpcoming()
    }

    /// Queues the item that follows the current one, replacing a stale one.
    private func refreshUpcoming() {
        guard let currentItem = player.currentItem else { return }
        let wanted = queue.indexAfterCurrentEnds.map { queue.items[$0] }
        let queued = player.items().drop { $0 !== currentItem }.dropFirst()
        if let first = queued.first, let info = loaded[ObjectIdentifier(first)], info.entryId == wanted?.id, queued.count == 1 {
            return
        }
        for item in queued {
            player.remove(item)
            forget(item)
        }
        guard let wanted, let next = makePlayerItem(for: wanted, offset: 0, transcoded: false) else { return }
        let known = knownTranscoding(wanted.element)
        register(next, entry: wanted, offset: 0, transcoded: known ?? false)
        player.insert(next, after: currentItem)
        if known == nil {
            // Learn it before anyone seeks in that item.
            let id = ObjectIdentifier(next)
            Task {
                let transcoded = await transcoding(wanted.element)
                if loaded[id]?.entryId == wanted.id { loaded[id]?.transcoded = transcoded }
            }
        }
    }

    private func makePlayerItem(for entry: PlayQueue<Item>.Entry, offset: Double, transcoded: Bool) -> AVPlayerItem? {
        guard let url = streamURL(for: entry.element, offset: transcoded ? offset : 0) else { return nil }
        return AVPlayerItem(url: url)
    }

    private func streamURL(for item: Item, offset: Double) -> URL? {
        guard let urls = appState?.client?.urls else { return nil }
        let forced = forcedAAC.contains(item.track.id)
        let accept = forced ? AudioCodec.apple.filter { $0 != .flac } : AudioCodec.apple
        let format: AudioTranscodeFormat? = forced ? .aac : nil
        let start = offset > 0 ? offset : nil
        return urls.trackStream(trackId: item.track.id, accept: accept, format: format, startSec: start, mediaKey: mediaKey)
    }

    /// Whether the server transcodes this song for our `accept` list, from the stream's
    /// response headers (a transcode has `X-Vault-Transcode: 1` and `Accept-Ranges: none`).
    /// Cached per song.
    private func transcoding(_ item: Item) async -> Bool {
        if let known = knownTranscoding(item) { return known }
        guard let url = streamURL(for: item, offset: 0) else { return false }
        let key = item.track.id
        var request = URLRequest(url: url)
        request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        do {
            // Only the headers are needed; dropping the byte stream cancels the download.
            let (_, response) = try await URLSession.shared.bytes(for: request)
            let http = response as? HTTPURLResponse
            let transcoded = http?.value(forHTTPHeaderField: "X-Vault-Transcode") == "1"
                || http?.value(forHTTPHeaderField: "Accept-Ranges") == "none"
            transcodedStreams[key] = transcoded
            return transcoded
        } catch {
            return false
        }
    }

    private func knownTranscoding(_ item: Item) -> Bool? {
        transcodedStreams[item.track.id]
    }

    private func register(_ playerItem: AVPlayerItem, entry: PlayQueue<Item>.Entry, offset: Double, transcoded: Bool) {
        let id = ObjectIdentifier(playerItem)
        loaded[id] = LoadedItem(entryId: entry.id, offset: offset, transcoded: transcoded, acceptsFLAC: !forcedAAC.contains(entry.element.track.id) && !transcoded)
        itemObservers[id] = [
            playerItem.observe(\.status, options: [.new]) { [weak self] item, _ in
                Task { @MainActor in self?.statusChanged(item) }
            },
        ]
    }

    private func emptyPlayer() {
        cancelStallWatch()
        playingItem = nil
        player.pause()
        player.removeAllItems()
        loaded = [:]
        itemObservers = [:]
    }

    private func forget(_ playerItem: AVPlayerItem) {
        let id = ObjectIdentifier(playerItem)
        loaded[id] = nil
        itemObservers[id] = nil
    }

    /// Fetches a fresh media key when needed; false when that failed.
    @discardableResult
    private func refreshMediaKey() async -> Bool {
        guard let mediaKeys else { return false }
        do {
            mediaKey = try await mediaKeys.key()
            return true
        } catch {
            if let message = appState?.message(for: error) { showNotice(message) }
            return false
        }
    }

    // MARK: - Player events

    private func currentItemChanged() {
        // The song before failed and the queue player already went on: its recovery comes first.
        if let was = playingItem, was !== player.currentItem, was.status == .failed, let info = loaded[ObjectIdentifier(was)] {
            return itemFailed(was, info: info)
        }
        guard let playerItem = player.currentItem else { return ranOut() }
        guard let info = loaded[ObjectIdentifier(playerItem)] else { return }
        // Went on by itself (a load sets `playingItem` before the player takes the item).
        let advanced = playerItem !== playingItem
        playingItem = playerItem
        if advanced {
            pendingSeek = nil
            cancelStallWatch()
            timeControlChanged()
        }
        // Forget items the queue player already let go of.
        let alive = Set(player.items().map(ObjectIdentifier.init))
        for id in loaded.keys where !alive.contains(id) {
            loaded[id] = nil
            itemObservers[id] = nil
        }
        if queue.current?.id != info.entryId, let entry = queue.move(toEntry: info.entryId) {
            position = info.offset
            startedItem(entry)
        } else if advanced, queue.repeatMode == .one {
            // The same song again (repeat one).
            position = 0
            if let entry = queue.current { startedItem(entry) }
        }
        Task {
            await refreshMediaKey()
            refreshUpcoming()
        }
    }

    /// The player has nothing left: the song ended with nothing queued behind it.
    private func ranOut() {
        // nil: stopped, or a failure is being dealt with. Another entry: a load of it is on its way.
        guard hasContent, let ended = playingItem, loaded[ObjectIdentifier(ended)]?.entryId == queue.current?.id else { return }
        playingItem = nil
        // The queue may not be over: the next song did not open while it waited behind this one.
        if let next = queue.indexAfterCurrentEnds {
            start(entryAt: next)
        } else {
            finishedQueue()
        }
    }

    private func statusChanged(_ playerItem: AVPlayerItem) {
        let id = ObjectIdentifier(playerItem)
        guard let info = loaded[id] else { return }
        switch playerItem.status {
        case .readyToPlay:
            if playerItem === player.currentItem { isInterrupted = false }
            if playerItem === player.currentItem, let seek = pendingSeek {
                pendingSeek = nil
                let entry = queue.current.flatMap { $0.id == info.entryId ? $0 : nil }
                let plan = HeldSongSeek.plan(
                    knownTranscoded: info.transcoded, serverAnswer: entry.flatMap { knownTranscoding($0.element) },
                    hasSeekableRanges: !playerItem.seekableTimeRanges.isEmpty, reloadedBefore: heldSeekReload == info.entryId
                )
                if case .reload(let remember) = plan, let index = queue.currentIndex, let entry {
                    // A seek made before the item was ready, in a song that turned out
                    // to be transcoded (a seek in it does nothing): the stream is asked
                    // for again from there. An item without ranges alone is not the
                    // server's word (an original file's ranges can be late): that load
                    // asks the server first, and only a second time without ranges and
                    // without an answer is remembered for the session.
                    if remember { transcodedStreams[entry.element.track.id] = true }
                    heldSeekReload = entry.id
                    Task { await load(index: index, at: seek, reloading: true) }
                } else {
                    player.seek(to: CMTime(seconds: seek, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                }
            }
        case .failed:
            itemFailed(playerItem, info: info)
        default:
            break
        }
    }

    /// A stream AVPlayer could not open: the song as it is gets one more try as AAC; after that it is skipped,
    /// unless it had stopped coming and was asked for again: then the player rests in it as before. After a few
    /// failures in a row (server down, media key refused) playback stops rather than cycling through the queue.
    /// Decided by the app's queue: the player may have dropped the item already.
    private func itemFailed(_ playerItem: AVPlayerItem, info: LoadedItem) {
        let wasPlaying = playerItem === playingItem
        forget(playerItem)
        let index = queue.items.firstIndex { $0.id == info.entryId }
        if let index {
            let trackId = queue.items[index].element.track.id
            if info.acceptsFLAC {
                forcedAAC.insert(trackId)
                transcodedStreams[trackId] = true
            } else if forcedAAC.remove(trackId) != nil {
                // The AAC did not open either: the format was not the reason (a server restarting, a dropped
                // connection). Next time the song is asked for as it is.
                transcodedStreams[trackId] = nil
            }
        }
        guard wasPlaying else {
            player.remove(playerItem)
            // Behind the song on screen: its AAC takes the place. If that does not open either, nothing is queued,
            // and the song is loaded (and told about) when its turn comes.
            if info.acceptsFLAC { refreshUpcoming() }
            return
        }
        // nothing of the old queue may go on meanwhile
        playingItem = nil
        player.removeAllItems()
        loaded = [:]
        itemObservers = [:]
        // another song was picked meanwhile: its load is on the way
        guard let index, queue.current?.id == info.entryId else { return }
        if info.acceptsFLAC {
            let at = position
            Task { await load(index: index, at: at, reloading: true) }
            return
        }
        // Still no server after a stall: the song and the place stay, nothing is skipped or counted.
        if isInterrupted { return stalled() }
        let title = queue.items[index].element.title
        consecutiveFailures += 1
        if consecutiveFailures >= min(queue.count, Self.maxConsecutiveFailures) {
            pause()
            showNotice(String(localized: "Playback stopped because the server isn’t sending audio. Try again later.", bundle: .localized))
            return
        }
        showNotice(String(localized: "Couldn’t play “\(title)”.", bundle: .localized))
        if let next = queue.nextIndex, next != index {
            start(entryAt: next, keepingWish: true)
        } else {
            pause()
        }
    }

    /// The last song played to its end: the player rests (an empty queue player otherwise goes on
    /// saying it is waiting to play).
    private func finishedQueue() {
        isFinished = true
        pause()
        isPlaying = false
        position = durationSec
        nowPlaying.update()
    }

    private func timeControlChanged() {
        let playing = player.timeControlStatus != .paused
        let buffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        if isPlaying != playing { isPlaying = playing }
        if isBuffering != buffering { isBuffering = buffering }
        if !playing { scrobble?.resetPosition() }
        if buffering, wantsPlayback { watchStall() } else { cancelStallWatch() }
        nowPlaying.update()
    }

    private func watchStall() {
        guard stallWatch == nil, let item = player.currentItem else { return }
        let timeout = stallTimeout
        stallWatch = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, let self else { return }
            self.stallWatch = nil
            guard self.player.currentItem === item, self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
            self.waitedTooLong(for: item)
        }
    }

    private func cancelStallWatch() {
        stallWatch?.cancel()
        stallWatch = nil
    }

    /// The stall watch ran out. A song that was heard, or has data to play, keeps its place (`stalled`). One that
    /// gave nothing at all since it was started is passed like a failed one, so it does not hold the queue.
    private func waitedTooLong(for item: AVPlayerItem) {
        let hasData = item.loadedTimeRanges.contains { $0.timeRangeValue.duration.seconds > 0 }
        guard !wasHeard, !hasData, !isInterrupted, let index = queue.currentIndex,
              let next = queue.nextIndex, next != index else { return stalled() }
        consecutiveFailures += 1
        guard consecutiveFailures < min(queue.count, Self.maxConsecutiveFailures) else { return stalled() }
        showNotice(String(localized: "Couldn’t play “\(queue.items[index].element.title)”.", bundle: .localized))
        emptyPlayer()
        start(entryAt: next, keepingWish: true)
    }

    /// The song waited for data too long (a cut connection, a silent server): the player says so and rests.
    private func stalled() {
        isInterrupted = true
        pause()
        emptyPlayer()
        isPlaying = false
        isBuffering = false
        showNotice(String(localized: "Playback stopped because the server isn’t sending audio. Try again later.", bundle: .localized))
        nowPlaying.update()
    }

    private func tick() {
        guard let playerItem = player.currentItem, let info = loaded[ObjectIdentifier(playerItem)], pendingSeek == nil else { return }
        let time = player.currentTime().seconds
        guard time.isFinite else { return }
        position = info.offset + time
        if player.timeControlStatus == .playing, time > 0.5 {
            wasHeard = true
            consecutiveFailures = 0
        }
        if isPlaying, var tracker = scrobble {
            if tracker.advance(to: position) {
                recordPlay(trackId: tracker.trackId)
            }
            scrobble = tracker
        }
    }

    /// Bookkeeping when an item becomes current.
    private func startedItem(_ entry: PlayQueue<Item>.Entry) {
        let track = entry.element.track
        scrobble = ScrobbleTracker(trackId: track.id, durationMs: track.durationMs)
        wasHeard = false
        nowPlaying.update()
    }

    private func recordPlay(trackId: Int) {
        guard let client = appState?.client else { return }
        Task { try? await client.recordPlay(trackId: trackId, at: Date()) }
    }

    // MARK: - Helpers

    private func activateSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
    }

    private func showNotice(_ message: String) {
        timedNotice.show(message)
    }
}
