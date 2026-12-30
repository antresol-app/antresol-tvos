import AVFoundation
import AVKit
import AntresolKit
import Foundation
import Observation
import UIKit

/// One playback screen of a stream an addon's way started: through the core's input player
/// (`/api/play/input/{id}`, which may need a while to get ready), or the addon's own stream with its
/// session and progress (`x/app/progress`). It drives an `AVPlayer` with the media-key URL, side-loads
/// the stream's text subtitles, keeps the server told how far it is, and asks again for a fresh stream
/// when the link goes stale.
@MainActor
@Observable
final class WayPlayerModel {
    enum State: Equatable {
        case preparing
        case playing
        case failed(String)
    }

    private(set) var state: State = .preparing
    /// Becomes true when playback is over; the screen then closes itself.
    private(set) var didFinish = false
    /// A new stream is being asked for (after the old one failed or expired).
    private(set) var isSwitching = false
    /// The stream's text subtitles, and the one on screen.
    private(set) var subtitles: [SubtitleTrack] = []
    private(set) var subtitleIndex: Int?
    private(set) var subtitleText: String?
    private(set) var isPaused = false
    /// «Enhance Dialogue» of an input's stream; nil: no switch (the addon's own stream has none).
    private(set) var dialogue: PlayDialogue?
    /// As sent with `/api/play/input`: auto until switched in this player, then on or off.
    private var dialogueChoice = "auto"
    /// A short message about subtitles that did not load, or what a way did (a `done` answer).
    private(set) var notice: String?
    /// The stream offered while this one has no picture yet; a later stall offers nothing.
    private(set) var instead: OfferInstead?
    /// The way's own step-by-step choice, over the stream («Audio & source…»); nil: not open.
    var chooser: WayLaunch?

    let player = AVPlayer()
    /// What the player was opened with. It stays the presentation's identity; `current` is what plays
    /// now (it changes when another source is chosen from the player).
    let request: PlaybackCoordinator.WayRequest
    private(set) var current: PlaybackCoordinator.WayRequest

    private weak var appState: AppState?
    private weak var coordinator: PlaybackCoordinator?
    private var client: APIClient? { appState?.client }
    private let preferences = PlayerPreferences()

    /// The input player's session (HLS keepalive and cleanup); nil for the addon's own stream.
    private var session: VideoPlaybackSession?
    private var reporter: PlaybackProgressReporter?
    private var source: PlaybackSource?
    /// The addon's own stream in use (it changes when a fresh one is asked for).
    private var stream: WayPlay?
    private var durationSec: Double = 0
    /// Where playback should (re)start: updated whenever it stops, so Try Again resumes there. nil until the
    /// stream's start is known: it is asked for again then, never taken as 0.
    private var requestedPosition: Double?
    private var metadata: [AVMetadataItem] = []
    private var cues: [SubtitleCue] = []
    private var pendingSeek: (item: ObjectIdentifier, playerTime: Double)?
    private var isStopped = false
    private var isRecovering = false
    /// How many picks the viewer has made that need a new stream: `restart` asks again while this moves, so
    /// the last pick wins over the one it is still loading.
    private var picks = 0
    private var wantedQuality: String?
    private var wantsStart = false
    /// The stream was paused when «Start Over» was chosen.
    private var wasPausedAtStart = false
    /// The loaded item starts playing once its first seek ends.
    private var playsAfterSeek = false
    /// The playing item's audio and subtitle renditions, and what the system panel chose in the item before,
    /// to be chosen again in this one.
    private var renditions: [(of: AVMediaCharacteristic, group: AVMediaSelectionGroup)] = []
    private var keptRenditions: [KeptRendition] = []

    /// A choice in one of the system panel's lists; nil `name`: nothing chosen (subtitles off).
    private struct KeptRendition {
        let of: AVMediaCharacteristic
        let language: String?
        let name: String?
    }
    /// The app is in the background and the HLS session was released.
    private var isSuspended = false
    /// The stream was playing when the choice opened over it.
    private var resumeAfterChooser = false
    /// A stream chosen over this one is about to take its place.
    private var replacing = false
    private var lastRecovery: Date?

    private var timeObserver: Any?
    private var notificationObservers: [NSObjectProtocol] = []
    private var keyValueObservers: [NSKeyValueObservation] = []
    private var subtitleTask: Task<Void, Never>?

    init(request: PlaybackCoordinator.WayRequest) {
        self.request = request
        current = request
        instead = request.instead
    }

    private var launch: WayLaunch { current.launch }

    /// The qualities of the addon's stream, when it offers a choice and the way to play another.
    var qualityChoice: StreamQuality? { stream?.qualityChoice }

    /// «Audio & source…»: every way's stream can offer the way's own choice again.
    var canChooseSource: Bool { state == .playing }

    /// The player's position in the file, seconds.
    var position: Double? { currentFilePosition }

    /// The player's 0 is not the film's: a stream resumed in the middle, as HLS the server cannot give whole,
    /// cannot be rewound to before the place it began at.
    var canStartOver: Bool { state == .playing && (source?.timelineOffset ?? 0) > 0 }

    // MARK: - Lifecycle

    func start(appState: AppState, coordinator: PlaybackCoordinator) async {
        self.appState = appState
        self.coordinator = coordinator
        metadata = Self.metadata(for: launch.card)
        await open(at: nil, fresh: false)
    }

    /// Try Again: from where playback stopped, with a fresh stream for the addon's own.
    func retry() async {
        guard case .failed = state else { return }
        await open(at: requestedPosition, fresh: true)
    }

    /// Writes the final position and releases what the server holds. Safe to call twice.
    func stop() async {
        guard !isStopped else { return }
        isStopped = true
        player.pause()
        subtitleTask?.cancel()
        await saveFinalPosition(atEnd: false)
        teardownPlayerItem()
        await release()
    }

    /// The app went to the background: saves the position.
    func flushProgress() {
        guard let reporter, let position = currentFilePosition else { return }
        let durationMs = Int(durationSec * 1000)
        guard durationMs > 0 else { return }
        Task {
            await reporter.update(positionMs: min(Int(position * 1000), durationMs), durationMs: durationMs)
            await reporter.flush()
        }
    }

    /// The app went to the background: saves the position and releases the input's HLS session,
    /// which counts toward the profile's limit. Direct play and the addon's own stream keep their item.
    func suspend() async {
        flushProgress()
        guard !isStopped, !isSuspended, state == .playing, source?.hlsSessionID != nil, let session else { return }
        isSuspended = true
        requestedPosition = currentFilePosition ?? requestedPosition
        player.pause()
        await session.stop()
    }

    /// The app is active again: starts a fresh session where playback was, paused.
    func resumeFromBackground() async {
        guard isSuspended else { return }
        isSuspended = false
        // it comes back paused: nothing to wait for, and the picture must show
        instead = nil
        await restart(reason: nil, autoplay: false)
    }

    /// Another of the stream's qualities, played from where this one is.
    func selectQuality(_ name: String) {
        // against the last pick, not the stream on screen: the one playing may be picked back while another loads
        guard let choice = qualityChoice, name != wantedQuality ?? choice.current, choice.offers(name) else { return }
        wantedQuality = name
        picks += 1
        Task { await restart(reason: nil) }
    }

    /// «Start Over»: the stream is asked for again from the film's beginning, and plays.
    func startOver() {
        guard canStartOver else { return }
        wasPausedAtStart = player.timeControlStatus == .paused
        wantsStart = true
        picks += 1
        Task { await restart(reason: nil) }
    }

    /// «Audio & source…»: the way's step-by-step choice opens over the stream, which waits.
    func chooseSource() {
        guard state == .playing, !isStopped, chooser == nil else { return }
        resumeAfterChooser = player.timeControlStatus != .paused
        player.pause()
        chooser = launch
    }

    /// The choice closed. A stream that was playing goes on, unless the choice replaces it.
    func chooserDismissed() {
        defer { replacing = false }
        guard !replacing else { return }
        resumeIfItWasPlaying()
    }

    private func resumeIfItWasPlaying() {
        guard !isStopped, state == .playing, resumeAfterChooser else { return }
        player.play()
    }

    /// The choice made a run whose stream takes this one's place: the old one must not start again.
    func beginReplacing() {
        replacing = true
    }

    /// What a run chosen over the stream came to: another stream plays from this one's position, in
    /// its place; a `done` answer is told as a notice and this stream goes on.
    func apply(_ result: WayRunResult, run: WayRunRequest, launch: WayLaunch, addons: AddonWays) {
        let source: PlaybackCoordinator.WayRequest.Source
        switch result {
        case .input(let id): source = .input(id)
        case .play(let play): source = .stream(play)
        case .done(let text):
            show(notice: text)
            addons.changed()
            replacing = false
            resumeIfItWasPlaying()
            return
        case .pick:
            replacing = false
            resumeIfItWasPlaying()
            return
        }
        // A task of its own: the chooser's sheet closing cancels the task that made the run, and a
        // stream that is opened from a cancelled task never starts.
        Task {
            replacing = false
            // a row of the chooser is the viewer's own pick
            await switchStream(to: PlaybackCoordinator.WayRequest(launch: launch, source: source, run: run, byHand: true))
        }
    }

    /// A short message over the picture, gone after a few seconds.
    private func show(notice text: String) {
        guard !text.isEmpty else { return }
        notice = text
        Task {
            try? await Task.sleep(for: .seconds(5))
            if notice == text { notice = nil }
        }
    }

    /// Picks a subtitle track (`nil`: off) and remembers its language.
    func selectSubtitle(_ index: Int?) {
        guard index != subtitleIndex else { return }
        let track = index.flatMap { index in subtitles.first { $0.index == index } }
        preferences.subtitleLanguage = track.flatMap { TrackLabels.normalizedLanguage($0.language) }
        showSubtitle(track)
    }

    /// «Enhance Dialogue»: the input's stream is asked for again at this position.
    func selectDialogue(_ on: Bool) {
        guard state == .playing, !isStopped, !isSuspended, dialogue != nil else { return }
        dialogueChoice = on ? "on" : "off"
        picks += 1
        Task { await restart(reason: nil) }
    }

    // MARK: - Opening the stream

    /// Asks the server for the stream and starts it at `position` (file seconds; the stream's own
    /// start when nil). `fresh` asks the addon for a new link first.
    private func open(at position: Double?, fresh: Bool) async {
        guard let client, let coordinator else { return }
        state = .preparing
        do {
            switch current.source {
            case .input(let id):
                try await openInput(id, at: position, client: client, coordinator: coordinator)
            case .stream(let first):
                var play = stream ?? first
                if fresh { play = try await freshStream(at: position, client: client) }
                try await openStream(play, at: position, client: client, coordinator: coordinator)
            }
        } catch is CancellationError {
            // Closed while preparing.
        } catch {
            fail(error)
        }
    }

    /// Another stream of the same title in place of this one, from where this one is: its position is
    /// saved and what it held on the server is let go, then the new one opens at that position.
    private func switchStream(to new: PlaybackCoordinator.WayRequest) async {
        guard !isStopped else { return }
        let position = currentFilePosition ?? requestedPosition
        player.pause()
        await saveFinalPosition(atEnd: false)
        teardownPlayerItem()
        await release()
        guard !isStopped else { return }
        stream = nil
        source = nil
        isSuspended = false
        durationSec = 0
        wantedQuality = nil
        wantsStart = false
        keptRenditions = []
        current = new
        instead = new.instead
        await open(at: position, fresh: false)
    }

    private func openInput(_ id: String, at position: Double?, client: APIClient, coordinator: PlaybackCoordinator) async throws {
        // The saved position: a failed request is not "from the beginning" (that would be saved over it).
        let start: Double
        if let position {
            start = position
        } else {
            start = try await client.inputInfo(id: id).startSec
        }
        requestedPosition = start
        await reporter?.stop()
        await session?.stop()
        let session = VideoPlaybackSession(
            client: client, mediaKeys: coordinator.mediaKeyStore(for: client), caps: PlayerDevice.caps,
            dataSaver: { DataSaver.isOn() }
        ) { play in
            try await client.startInputPlay(id: id, play)
        }
        await session.onEnded { [weak self] end in
            Task { @MainActor in
                switch end {
                case .expired: await self?.restart(reason: nil)
                case .unauthorized: self?.fail(APIError.unauthorized(message: nil))
                }
            }
        }
        self.session = session
        let source = try await session.start(at: start, options: PlaybackOptions(enhanceDialogue: dialogueChoice))
        guard !isStopped else {
            await session.stop()
            return
        }
        reporter = PlaybackProgressReporter { positionMs, durationMs, keepalive in
            try await client.updateInputProgress(id: id, positionMs: positionMs, durationMs: durationMs, keepalive: keepalive)
        }
        begin(source)
    }

    private func openStream(
        _ play: WayPlay, at position: Double?, autoplay: Bool = true, client: APIClient, coordinator: PlaybackCoordinator
    ) async throws {
        let key = try await coordinator.mediaKeyStore(for: client).key()
        guard !isStopped else {
            await drop(play, client: client)
            return
        }
        guard let url = client.urls.playback(play.response, mediaKey: key) else {
            throw APIError.invalidURL(play.response.url)
        }
        let start = position ?? play.response.startSec
        requestedPosition = start
        stream = play
        await reporter?.stop()
        reporter = nil
        if let sessionId = play.session {
            let addon = launch.way.addonId
            let wayId = launch.way.way.id
            let target = launch.target
            let path = play.progress.path
            let byHand = current.byHand, voices = current.voices
            reporter = PlaybackProgressReporter(interval: play.progress.every) { positionMs, durationMs, _ in
                let finished = UpNext.isFinished(positionSec: Double(positionMs) / 1000, durationSec: Double(durationMs) / 1000)
                try await client.wayProgress(
                    addon: addon, path: path,
                    WayProgressUpdate(session: sessionId, way: wayId, target: target, positionMs: positionMs, durationMs: durationMs,
                                      finished: finished, byHand: byHand, voices: voices)
                )
            }
        }
        begin(PlaybackSource(response: play.response, url: url, startPosition: start), autoplay: autoplay)
    }

    /// `POST x/app/run` again for the same choice with `refresh`: a new link for a stream whose old
    /// one went stale (the media answered 410), or the same stream in another `quality`. The old
    /// session is closed.
    private func freshStream(at position: Double?, quality: String? = nil, client: APIClient) async throws -> WayPlay {
        var run = current.run
        run.refresh = true
        // The ref the answer gave plays this very stream again, in the quality it plays in; an addon that
        // gave none is asked the call as it was.
        if let ref = stream?.ref { run.ref = ref }
        run.quick = run.ref == nil ? true : nil
        // Always where the player is, 0 included: left out, the addon would start at its own saved position
        // (which is what is wanted while the player has none).
        if let position { run.startSec = max(position, 0) }
        // Another of the qualities the answer offered.
        run.quality = quality
        guard case .play(let play) = try await client.wayRun(addon: launch.way.addonId, run) else {
            throw PlayerError.playbackFailed
        }
        if let old = stream?.session, old != play.session {
            try? await client.wayStopPlay(addon: launch.way.addonId, session: old)
        }
        return play
    }

    /// Lets go of a stream that arrived when there was no player left for it: `release` never knew it.
    private func drop(_ play: WayPlay, client: APIClient) async {
        guard let session = play.session else { return }
        try? await client.wayStopPlay(addon: launch.way.addonId, session: session)
    }

    /// Starts `source` in the player and reports the stream as playing (or paused, without `autoplay`).
    private func begin(_ source: PlaybackSource, autoplay: Bool = true) {
        self.source = source
        dialogue = source.response.dialogue
        if source.response.durationMs > 0 { durationSec = Double(source.response.durationMs) / 1000 }
        // the track on screen, when this is the same stream taken again (the language alone may name another)
        let shown = subtitles.first { $0.index == subtitleIndex }
        subtitles = source.response.subtitles.filter(\.isText)
        let same = shown.flatMap { old in
            subtitles.first { $0.lang == old.lang && $0.title == old.title && $0.forced == old.forced }
        }
        isSwitching = false
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        load(source, autoplay: autoplay)
        state = .playing
        showSubtitle(same ?? preferences.subtitle(for: subtitles))
        if let reporter {
            Task { await reporter.start() }
        }
    }

    /// Takes the stream again: after the server's session expired, the player failed (a stale link, a dropped
    /// connection), the app came back, or the viewer picked a quality, «Enhance Dialogue» or «Start Over».
    /// A second failure within 30 s is shown as an error instead.
    private func restart(reason: Error?, autoplay: Bool? = nil) async {
        guard !isStopped, !isSuspended, !isRecovering, state == .playing, let client, let coordinator else { return }
        if let reason {
            if let lastRecovery, Date().timeIntervalSince(lastRecovery) < 30 {
                fail(reason)
                return
            }
            lastRecovery = Date()
        }
        isRecovering = true
        isSwitching = true
        defer {
            isRecovering = false
            isSwitching = false
            wantedQuality = nil
            wantsStart = false
        }
        var asked = picks
        // Where to stand and whether to play are read once the answer is in: what the viewer does while it
        // loads is kept.
        func standing(else position: Double) -> (at: Double, play: Bool) {
            let playing = pendingSeek != nil ? playsAfterSeek : player.timeControlStatus != .paused
            if wantsStart { return (0, reason != nil || wasPausedAtStart || playing) }
            return (currentFilePosition ?? position, reason != nil || (autoplay ?? playing))
        }
        do {
            // Once more for each pick made while the stream was on its way.
            repeat {
                asked = picks
                // `begin` of the stream before this one took the spinner down
                isSwitching = true
                let position = wantsStart ? 0 : currentFilePosition ?? requestedPosition ?? 0
                switch current.source {
                case .input:
                    guard let session else { return }
                    let fresh = try await session.start(at: position, options: PlaybackOptions(enhanceDialogue: dialogueChoice))
                    guard !isStopped, !isSuspended, state == .playing else { return }
                    guard asked == picks else { continue }
                    let (at, play) = standing(else: position)
                    wantsStart = false
                    let source = PlaybackSource(response: fresh.response, url: fresh.url, startPosition: at)
                    self.source = source
                    requestedPosition = at
                    dialogue = fresh.response.dialogue
                    load(source, autoplay: play)
                case .stream:
                    let renewed = try await freshStream(at: position, quality: wantedQuality, client: client)
                    guard !isStopped, state == .playing else {
                        await drop(renewed, client: client)
                        return
                    }
                    guard asked == picks else {
                        // never shown, but it is the one whose session the next run closes
                        stream = renewed
                        continue
                    }
                    let (at, play) = standing(else: position)
                    wantsStart = false
                    try await openStream(renewed, at: at, autoplay: play, client: client, coordinator: coordinator)
                }
            } while asked != picks
        } catch is CancellationError {
            return
        } catch {
            let fromStart = wantsStart
            fail(error)
            // Try Again starts where the viewer asked to
            if fromStart { requestedPosition = 0 }
        }
    }

    // MARK: - Subtitles

    private func showSubtitle(_ track: SubtitleTrack?) {
        subtitleTask?.cancel()
        cues = []
        subtitleText = nil
        subtitleIndex = track?.index
        guard let track, let path = track.url, let client else { return }
        subtitleTask = Task { [weak self] in
            do {
                let cues = try await client.subtitleCues(path: path)
                guard !Task.isCancelled, let self else { return }
                self.cues = cues
                self.updateSubtitle()
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.subtitleIndex = nil
                self.show(notice: String(localized: "Subtitles could not be loaded.", bundle: .localized))
            }
        }
    }

    private func updateSubtitle() {
        guard !cues.isEmpty, let position = currentFilePosition else {
            if subtitleText != nil { subtitleText = nil }
            return
        }
        let text = WebVTT.cue(at: position, in: cues)?.text
        if text != subtitleText { subtitleText = text }
    }

    // MARK: - Player item

    private func load(_ source: PlaybackSource, autoplay: Bool = true) {
        keepRenditions()
        teardownPlayerItem()
        playsAfterSeek = autoplay
        let item = AVPlayerItem(asset: VideoPlayerModel.asset(for: source, client: client))
        item.externalMetadata = metadata
        let itemID = ObjectIdentifier(item)
        let seek = source.initialPlayerSeek
        // Seeking waits for `readyToPlay`: a seek sent earlier can be dropped.
        pendingSeek = seek > 0 ? (itemID, seek) : nil
        player.replaceCurrentItem(with: item)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.recordPosition()
                self?.updateSubtitle()
            }
        }
        let center = NotificationCenter.default
        notificationObservers = [
            center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.playbackEnded() }
            },
            center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] note in
                let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                Task { @MainActor in await self?.itemFailed(itemID, error: error) }
            },
        ]
        keyValueObservers = [
            item.observe(\.status, options: [.new]) { [weak self] item, _ in
                let status = item.status
                let error = item.error
                Task { @MainActor in
                    switch status {
                    case .readyToPlay: self?.itemReady(itemID, autoplay: autoplay)
                    case .failed: await self?.itemFailed(itemID, error: error)
                    default: break
                    }
                }
            },
            player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
                let paused = player.timeControlStatus == .paused
                Task { @MainActor in
                    guard let self else { return }
                    if self.isPaused != paused { self.isPaused = paused }
                    if self.player.timeControlStatus == .playing { self.instead = nil }
                    if paused { self.flushProgress() }
                }
            },
        ]
        if autoplay, pendingSeek == nil { player.play() }
    }

    private func isCurrentItem(_ id: ObjectIdentifier) -> Bool {
        player.currentItem.map(ObjectIdentifier.init) == id
    }

    /// Performs the initial seek once the item can seek, then starts playing.
    private func itemReady(_ id: ObjectIdentifier, autoplay: Bool) {
        Task { await restoreRenditions(id) }
        guard let pending = pendingSeek, pending.item == id, isCurrentItem(id) else { return }
        player.seek(
            to: CMTime(seconds: pending.playerTime, preferredTimescale: 600),
            toleranceBefore: .zero, toleranceAfter: .zero
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, let pending = self.pendingSeek, pending.item == id else { return }
                self.pendingSeek = nil
                if autoplay, self.isCurrentItem(id), !self.isStopped { self.player.play() }
            }
        }
    }

    /// What the system panel has chosen in the item about to be replaced. An item that never got ready keeps
    /// what was kept for it.
    private func keepRenditions() {
        guard let item = player.currentItem, !renditions.isEmpty else { return }
        keptRenditions = renditions.map { list in
            let chosen = item.currentMediaSelection.selectedMediaOption(in: list.group)
            return KeptRendition(of: list.of, language: chosen?.extendedLanguageTag, name: chosen?.displayName)
        }
    }

    /// Lists the ready item's renditions and chooses in them what was chosen in the item before.
    private func restoreRenditions(_ id: ObjectIdentifier) async {
        guard let item = player.currentItem, ObjectIdentifier(item) == id else { return }
        var lists: [(of: AVMediaCharacteristic, group: AVMediaSelectionGroup)] = []
        for characteristic in [AVMediaCharacteristic.audible, .legible] {
            if let group = try? await item.asset.loadMediaSelectionGroup(for: characteristic) { lists.append((characteristic, group)) }
        }
        guard isCurrentItem(id) else { return }
        for list in lists {
            guard let kept = keptRenditions.first(where: { $0.of == list.of }) else { continue }
            guard let name = kept.name else {
                if list.group.allowsEmptySelection { item.select(nil, in: list.group) }
                continue
            }
            let same = list.group.options.filter { $0.extendedLanguageTag == kept.language }
            if let option = same.first(where: { $0.displayName == name }) ?? same.first { item.select(option, in: list.group) }
        }
        keptRenditions = []
        renditions = lists
    }

    private func itemFailed(_ id: ObjectIdentifier, error: Error?) async {
        guard isCurrentItem(id) else { return }
        await restart(reason: error ?? PlayerError.playbackFailed)
    }

    private func playbackEnded() {
        Task {
            await saveFinalPosition(atEnd: true)
            didFinish = true
        }
    }

    private func teardownPlayerItem() {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        notificationObservers.forEach(NotificationCenter.default.removeObserver)
        notificationObservers = []
        keyValueObservers.forEach { $0.invalidate() }
        keyValueObservers = []
        player.replaceCurrentItem(with: nil)
        renditions = []
        pendingSeek = nil
        subtitleText = nil
    }

    // MARK: - Position and progress

    /// The file position of the player, if it has one.
    private var currentFilePosition: Double? {
        guard let source, player.currentItem != nil else { return nil }
        if pendingSeek != nil { return source.startPosition }
        let time = player.currentTime().seconds
        guard time.isFinite else { return nil }
        return source.filePosition(playerTime: time)
    }

    /// The length of a stream that did not say it is the player's, once the player knows it.
    private func learnDuration() {
        guard durationSec <= 0, let source, let length = player.currentItem?.duration.seconds, length.isFinite, length > 0 else { return }
        durationSec = source.filePosition(playerTime: length)
    }

    /// Hands the current position to the progress reporter (once the length is known: the server
    /// refuses a position past the end).
    private func recordPosition() {
        learnDuration()
        guard let reporter, let position = currentFilePosition, durationSec > 0 else { return }
        let durationMs = Int(durationSec * 1000)
        Task { await reporter.update(positionMs: min(Int(position * 1000), durationMs), durationMs: durationMs) }
    }

    /// Writes the last position (the full length when the stream played to its end) and stops
    /// periodic reporting.
    private func saveFinalPosition(atEnd: Bool) async {
        guard let reporter else { return }
        learnDuration()
        let durationMs = Int(durationSec * 1000)
        if durationMs > 0 {
            if atEnd {
                await reporter.update(positionMs: durationMs, durationMs: durationMs)
            } else if let position = currentFilePosition {
                await reporter.update(positionMs: min(Int(position * 1000), durationMs), durationMs: durationMs)
            }
        }
        await reporter.stop()
        self.reporter = nil
    }

    /// Releases what the server holds for the stream: the core's HLS session of an input, or the
    /// addon's own session (`DELETE x/app/play/{session}`, errors ignored).
    private func release() async {
        await session?.stop()
        session = nil
        if let sessionId = stream?.session, let client {
            try? await client.wayStopPlay(addon: launch.way.addonId, session: sessionId)
        }
    }

    /// Shows the error and lets go of everything that would keep running behind it. The last
    /// position is saved and kept for Try Again.
    private func fail(_ error: Error) {
        guard !Task.isCancelled, !isStopped else { return }
        isSwitching = false
        player.pause()
        if let position = currentFilePosition { requestedPosition = position }
        let message = appState?.message(for: error)
        teardownPlayerItem()
        source = nil
        let reporter = self.reporter
        self.reporter = nil
        let session = self.session
        self.session = nil
        let positionMs = requestedPosition.map { Int($0 * 1000) }
        let durationMs = Int(durationSec * 1000)
        Task {
            if let reporter {
                if durationMs > 0, let positionMs { await reporter.update(positionMs: min(positionMs, durationMs), durationMs: durationMs) }
                await reporter.stop()
            }
            await session?.stop()
        }
        guard let message else { return }
        if let apiError = error as? APIError, apiError.isTooManySessions {
            state = .failed(apiError.serverMessage ?? String(localized: "This profile is already watching on another device. Stop playback there and try again.", bundle: .localized))
        } else {
            state = .failed(message)
        }
    }

    // MARK: - Metadata

    /// Title and context line for the player's info panel.
    static func metadata(for card: Card) -> [AVMetadataItem] {
        var items = [item(.commonIdentifierTitle, card.title)]
        // Only an episode's subtitle is one (a movie's or series' is its genres, shown in place of the title).
        if card.kind == .episode, !card.subtitle.isEmpty {
            items.append(item(.iTunesMetadataTrackSubTitle, card.subtitle))
        }
        return items
    }

    private static func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = identifier
        item.value = value as NSString
        item.extendedLanguageTag = "und"
        return item
    }
}
