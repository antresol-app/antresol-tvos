import AVFoundation
import AVKit
import AntresolKit
import Foundation
import Observation
import UIKit

/// One playback screen: resolves what to play, offers to resume, asks the server how to
/// play it (`/api/play`), drives an `AVPlayer` with the media-key URL and keeps the
/// server in sync — progress every 10 s and on pause, HLS keepalive, session cleanup.
/// It also owns the transport-bar menus (audio, subtitles, quality), the side-loaded
/// WebVTT subtitles, the "Up Next" episode proposal and the skip pills of the recap, intro
/// and credits (`SkipTracker`).
@MainActor
@Observable
final class VideoPlayerModel {
    enum State: Equatable {
        case preparing
        /// Waiting for "Resume from …" / "Play" and "Start Over", and the places of other profiles
        /// (`family`: «Дарья · 1:12:40»; empty: as before). A Family member whose place the Family's watching moved
        /// also gets its own mark (`own`: «Моя отметка · С1 Э2 0:43»).
        case resumePrompt(positionSec: Double, family: [FamilyMember], own: OwnMarkReturn? = nil)
        case playing
        case failed(String)
    }

    /// The next episode of a series, offered near the end of the current one.
    struct UpNextOffer {
        let episode: EpisodeCard
        let title: String
        let overview: String
        let image: UIImage?
    }

    private(set) var state: State = .preparing
    /// The item being played (or prepared): used for titles and backgrounds.
    private(set) var card: Card
    private(set) var durationSec: Double = 0
    /// Becomes true when playback is over; the screen then closes itself.
    private(set) var didFinish = false
    /// A new stream is being prepared (track, quality or episode change).
    private(set) var isSwitching = false
    /// A short message about a failed track or quality change.
    var notice: String? { timedNotice.message }
    /// What the transport-bar menus show.
    private(set) var menus = PlayerMenuState()
    /// The subtitle cue on screen, if any.
    private(set) var subtitleText: String?
    /// Paused: the transport bar is up, so subtitles move above it.
    private(set) var isPaused = false
    /// What the skip pills show over the video (the player's contextual actions).
    private(set) var skipOverlay = SkipOverlay()

    let player = AVPlayer()

    private let request: PlaybackCoordinator.Request
    private let preferences = PlayerPreferences()
    private weak var appState: AppState?
    private weak var coordinator: PlaybackCoordinator?
    private var client: APIClient? { appState?.client }

    private var item: ItemDetail?
    private var rememberTask: Task<Void, Never>?
    private var file: FileInfo?
    private var session: VideoPlaybackSession?
    private var reporter: PlaybackProgressReporter?
    private var source: PlaybackSource?
    private var options = PlaybackOptions()
    /// «Enhance Dialogue» as sent with `/api/play`: auto until switched in this player, then on or
    /// off; kept across seeks and next episodes.
    private var dialogueChoice = "auto"
    private var cues: [SubtitleCue] = []
    private var metadata: [AVMetadataItem] = []
    private var upNext: UpNextOffer?
    private var upNextDeclined = false
    /// «Family»: a place of another profile the player was sent to; until it plays on there the
    /// position saved is the one before the jump.
    private var familyHold: FamilyHold?
    /// Which other profiles' places the prompt may offer (`FamilyOffer`): what the start asked for, and
    /// nothing for the episode that follows by itself or once the prompt has been shown.
    private var familyOffer: FamilyOffer
    /// The prompt may offer the own mark: the first open only, and not when the page that started it offered it.
    private var asksOwnMark: Bool
    /// The addons that play titles of a kind (`movie`, `series`) for this profile: «Моя отметка» puts their own
    /// history back too. Set by the screen.
    @ObservationIgnored var ownMarkAddons: @MainActor (String) -> [String] = { _ in [] }
    /// The skip state of the current file.
    private var skip = SkipTracker(segments: [])
    /// The pill of the segment playing, as of the last position tick.
    private var skipPill: SkipPill?
    /// The note of an automatic skip and when it goes.
    private var skipNote: (note: SkipNote, until: TimeInterval)?
    /// The profile's «Пропускать сам» (all off until it arrives, and on older servers).
    private var autoSkip = AutoSkip()
    /// The system transport bar is on screen.
    private var controlsVisible = false
    private var lastRecovery: Date?
    private var isStopped = false
    /// Where playback should (re)start: the requested start, updated when the item is torn
    /// down after a failure, so Try Again resumes there and not at 0.
    private var requestedPosition: Double = 0
    /// `item`'s start is known (a session was begun for it). Not yet while its saved
    /// position is being asked for: a retry then asks again (`PlaybackRetry`).
    private var startResolved = false
    /// The start point the card was last opened with: a retry that opens it again asks
    /// the same way (a series card resolves to an episode, which is not the request's
    /// card any more, and "ask" must still ask).
    private var lastStart: PlaybackCoordinator.StartPoint = .resume
    /// The player item still waiting for its initial seek; until then the player's time is
    /// not the file position, so progress reads `source.startPosition` instead.
    private var pendingSeek: (item: ObjectIdentifier, playerTime: Double, autoplay: Bool)?
    /// Track and quality choices not yet applied; menu picks made during a switch add up here.
    private var pendingOptions: PlaybackOptions?
    /// A new server session is needed whatever the options say.
    private var pendingRestart: PendingRestart?
    /// Where the next stream is to stand: a seek made while it is on its way, or the one that asked for it.
    /// It is what is saved until that stream is in.
    private var wantedPosition: Double?
    /// `reload` is at work: a request for a new stream is on its way.
    private var isReloading = false
    /// Play (true) or pause (false) pressed while a stream was on its way.
    private var playPressed: Bool?
    /// Bumped when another file takes the player: what was asked for the old one is dropped.
    private var streamGeneration = 0

    private struct PendingRestart {
        /// Playing once the new stream is in, unless the viewer presses otherwise meanwhile; nil: as it is then.
        var play: Bool?
        /// The player failed: the new stream plays.
        var failed = false
    }
    /// The app is in the background and the HLS session was released.
    private var isSuspended = false

    private var timeObserver: Any?
    private var notificationObservers: [NSObjectProtocol] = []
    private var keyValueObservers: [NSKeyValueObservation] = []
    private var subtitleTask: Task<Void, Never>?
    @ObservationIgnored private let timedNotice = TimedNotice()
    private var sideTasks: [Task<Void, Never>] = []

    init(request: PlaybackCoordinator.Request) {
        self.request = request
        self.card = request.card
        self.familyOffer = request.familyOffer
        self.asksOwnMark = request.asksOwnMark
    }

    /// The player's 0 is not the film's: a stream resumed in the middle, as HLS the server cannot give whole.
    var canStartOver: Bool { state == .playing && (source?.timelineOffset ?? 0) > 0 }

    // MARK: - Lifecycle

    func start(appState: AppState, coordinator: PlaybackCoordinator) async {
        self.appState = appState
        self.coordinator = coordinator
        loadAutoSkip()
        await open(request.card, from: request.start)
    }

    /// Retries after an error: from the last known (or requested) position, once the item
    /// and its start are known; before that the card is opened again, which asks for its
    /// saved position again (a failed progress request must not become a start at 0).
    func retry() async {
        // Only from the error screen: a second press that arrives while the first retry
        // is under way must not open the item a second time.
        guard case .failed = state else { return }
        let plan = PlaybackRetry.plan(
            resolvedItemId: item?.id, cardId: card.id, startResolved: startResolved,
            playerPosition: currentFilePosition, requestedPosition: requestedPosition
        )
        switch plan {
        case .restart(let position):
            await begin(at: position)
        case .reopen:
            // First open, a failed episode switch, or a saved position that did not arrive.
            await open(card, from: lastStart)
        }
    }

    /// The answer to the resume prompt.
    func choose(resume: Bool) async {
        guard case .resumePrompt(let position, _, _) = state else { return }
        await begin(at: resume ? position : 0)
    }

    /// «Моя отметка»: what the Family wrote over this profile's place goes back to its own mark (the library's, and
    /// the addons' that play the title too), then the mark's episode plays from there; a finished one plays the
    /// series on. A refusal is the error screen (Try Again opens the item again).
    func chooseOwnMark() async {
        guard case .resumePrompt(_, _, let own?) = state, let client else { return }
        state = .preparing
        do {
            var back = own
            back.target = await addonTarget(of: back, client: client)
            back.addons = back.target.map { ownMarkAddons($0.kind) } ?? []
            switch try await client.returnToOwnMark(back) {
            case .item(let id, let positionSec):
                if id != item?.id {
                    try setItem(try await client.item(id: id), client: client)
                }
                await begin(at: positionSec)
            case .series(let id):
                familyOffer = .none
                await open(Card(id: id, kind: .series, title: card.title), from: .resume)
            case .way:
                break
            }
        } catch {
            fail(error)
        }
    }

    /// What the addons name the title of a library mark by (the movie's or the series' TMDB id); nil when no addon
    /// plays such titles or the id is not known.
    private func addonTarget(of back: OwnMarkReturn, client: APIClient) async -> WayTarget? {
        let kind = back.seriesId == nil ? "movie" : "series"
        guard back.library != nil, !ownMarkAddons(kind).isEmpty else { return nil }
        let tmdbId: Int?
        if let seriesId = back.seriesId {
            tmdbId = try? await client.item(id: seriesId).tmdbId
        } else {
            tmdbId = item?.tmdbId
        }
        guard let tmdbId, tmdbId > 0 else { return nil }
        return WayTarget(kind: kind, tmdbId: tmdbId, inLibrary: true)
    }

    /// The prompt's row of another profile: their place becomes this profile's own (the server
    /// copies it, theirs is never written) and playback starts there, in their episode when that is
    /// another one. A refused adopt (404: they are not in the family view, or have no place there
    /// any more) is no error: playback still starts at their position, taking nothing.
    func chooseFamily(_ member: FamilyMember) async {
        guard case .resumePrompt = state, let client else { return }
        state = .preparing
        do {
            _ = try? await client.adoptProgress(itemId: member.itemId, userId: member.userId)
            if member.itemId != item?.id {
                let episode = try await client.item(id: member.itemId)
                try setItem(episode, client: client)
            }
            await begin(at: Double(member.positionMs) / 1000)
        } catch {
            fail(error)
        }
    }

    /// Writes the final position and releases the server session. Safe to call twice.
    func stop() async {
        guard !isStopped else { return }
        isStopped = true
        player.pause()
        subtitleTask?.cancel()
        await saveFinalPosition(atEnd: false)
        teardownPlayerItem()
        sideTasks.forEach { $0.cancel() }
        await session?.stop()
    }

    /// The app went to the background: saves the position and releases the HLS session,
    /// which counts toward the profile's limit (§5.6). Direct play keeps its item.
    func suspend() async {
        flushProgress()
        guard !isStopped, !isSuspended, state == .playing, source?.hlsSessionID != nil, let session else { return }
        isSuspended = true
        requestedPosition = wantedPosition ?? currentFilePosition ?? requestedPosition
        player.pause()
        await session.stop()
    }

    /// The app is active again: starts a fresh session where playback was, paused.
    func resumeFromBackground() async {
        guard isSuspended else { return }
        isSuspended = false
        restart(reason: nil, at: requestedPosition, play: false)
    }

    /// Saves the position now (pause, app going to the background).
    func flushProgress() {
        guard let reporter, let position = positionToSave() else { return }
        let durationMs = Int(durationSec * 1000)
        Task {
            await reporter.update(positionMs: Int(position * 1000), durationMs: durationMs)
            await reporter.flush()
        }
    }

    // MARK: - Menus

    func selectAudio(_ index: Int) {
        guard index != menus.audioIndex, let track = menus.audio.first(where: { $0.index == index }) else { return }
        preferences.audioLanguage = TrackLabels.normalizedLanguage(track.language)
        remember(TrackChoice(track))
        // A voice-over file beside the video (or its cleaned version) is asked for by its
        // id too: a file added meanwhile shifts the 2000+ positions.
        requestOptions {
            $0.audioIndex = index
            $0.audioSrc = track.external ? track.src : nil
        }
    }

    /// The voice chosen in an episode is kept for its series on the server, one after another.
    private func remember(_ choice: TrackChoice) {
        guard let client, let item, item.kind == .episode else { return }
        let previous = rememberTask
        rememberTask = Task {
            await previous?.value
            // an older server keeps none: nothing to say
            try? await client.rememberAudio(itemId: item.id, choice)
        }
    }

    /// «Enhance Dialogue»: the stream is asked for again here, with the same audio track.
    func selectDialogue(_ on: Bool) {
        guard menus.dialogue != nil else { return }
        let choice = on ? "on" : "off"
        dialogueChoice = choice
        requestOptions { $0.enhanceDialogue = choice }
    }

    func selectQuality(_ quality: VideoQuality) {
        // «Экономия трафика»: the menu offers no other row, the pick would not play anyway
        guard quality != menus.quality, !menus.dataSaver else { return }
        preferences.quality = quality
        requestOptions { $0.quality = quality }
    }

    /// Shows a text subtitle, burns in an image subtitle, or turns subtitles off (`nil`).
    func selectSubtitle(_ index: Int?) {
        guard index != menus.subtitleIndex else { return }
        let track = index.flatMap { index in menus.subtitles.first { $0.index == index } }
        preferences.subtitleLanguage = track.flatMap { TrackLabels.normalizedLanguage($0.language) }
        showSubtitle(track)
    }

    // MARK: - Up Next

    func acceptUpNext() {
        guard let offer = upNext else { return }
        upNext = nil
        // The old file keeps playing its credits until the switch has its answer: its skip
        // state must not step meanwhile («Skip Credits» there would end the player).
        isSwitching = true
        dropStreamRequests()
        resetSkip(SkipTracker(segments: []))
        // The next episode follows the one just watched: it starts by itself, with no prompt.
        familyOffer = .none
        Task {
            await finishCurrent(atEnd: false)
            await open(offer.episode.card, from: .resume)
        }
    }

    func declineUpNext() {
        upNextDeclined = true
        withdrawProposal()
        // «Смотреть титры»: no next episode by itself at these credits either.
        skip.creditsDismissed = true
        updateSkip()
    }

    /// The Up Next panel is the credits' «Следующая серия» («Смотреть титры» beside it).
    var upNextAtCredits: Bool {
        guard let credits = skip.credits, let start = proposalFileTime else { return false }
        return start == credits.startSec
    }

    /// How far «Следующая серия» has filled at the credits (0…1), nil when it does not count
    /// down (autoplay off, or a scene follows the credits).
    var creditsCountdownFill: Double? {
        guard preferences.autoplayNext, let credits = skip.credits, upNextAtCredits,
              !SkipSegments.postCreditsScene(credits, durationSec: durationSec)
        else { return nil }
        if case .next(let fill, true)? = skipPill { return fill }
        return 0
    }

    /// The offered episode's synopsis, for the Up Next panel.
    var upNextOverview: String {
        upNext?.overview ?? ""
    }

    /// When the next episode starts by itself (the end of this one), for the panel's
    /// countdown; nil when autoplay is off.
    var upNextAutoplayDate: Date? {
        guard preferences.autoplayNext, let position = currentFilePosition, durationSec > position else { return nil }
        return Date().addingTimeInterval(durationSec - position)
    }

    /// The Up Next panel while it is on screen; reaching the end accepts through it so
    /// the player dismisses it the usual way.
    @ObservationIgnored weak var proposalController: AVContentProposalViewController?

    // MARK: - Opening an item

    private func open(_ target: Card, from start: PlaybackCoordinator.StartPoint) async {
        guard let client else {
            isSwitching = false
            return
        }
        card = target
        familyAsk = nil
        lastStart = start
        startResolved = false
        if state == .playing {
            isSwitching = true
        } else {
            state = .preparing
        }
        // The media key the session will need is fetched beside the item (the store shares
        // one request), and so is a movie's or episode's saved position; a series' episode
        // is only known once its item arrived.
        if let coordinator {
            let mediaKeys = coordinator.mediaKeyStore(for: client)
            Task { _ = try? await mediaKeys.key() }
        }
        let fixed = start.fixedPosition
        let asksEarly = start != .beginning && fixed == nil && (target.kind == .movie || target.kind == .episode)
        do {
            async let early: PlaybackProgress? = asksEarly ? client.progress(itemId: target.id) : nil
            let detail = try await playableItem(for: target, client: client)
            // The other profiles' places in it (the prompt may offer them), asked beside the
            // saved position; they never hold playback up for long.
            let scope = FamilyResume.scope(
                requested: familyOffer, fromBeginning: start == .beginning || fixed != nil, cardIsSeries: target.kind == .series || target.kind == .season,
                kid: appState?.currentUser?.isKid == true
            )
            try setItem(detail, client: client)
            // Asked now, beside the saved position; a film or a chosen episode shares the transport bar's request.
            if let asked = Self.familyItem(of: detail, scope: scope) { _ = askFamily(asked, client: client) }
            var position: Double = 0
            var saved: PlaybackProgress?
            if let fixed {
                position = fixed
            } else if start != .beginning {
                // A failed request is not "no progress" (the server answers that with an
                // empty one): playing from 0 would write over the saved position, so the
                // error is shown with Try Again instead.
                if asksEarly, detail.id == target.id {
                    saved = try await early
                } else {
                    saved = try await client.progress(itemId: detail.id)
                }
                position = ResumePolicy.videoStartSec(saved)
            }
            // The own mark is the profile's own watching, so a kid is offered it like any member (and as the pages show it).
            let ownScope = FamilyResume.ownScope(
                requested: familyOffer, fromBeginning: start == .beginning || fixed != nil, cardIsSeries: target.kind == .series || target.kind == .season
            )
            let own = asksOwnMark && ownScope != .none ? await ownMark(of: detail, saved: saved, scope: ownScope, client: client) : nil
            // With a place of its own to resume, the prompt is worth a longer wait for the others'.
            let others = await otherPlaces(of: detail, scope: scope, wait: position > 0 ? .seconds(Self.familyPatience) : .seconds(1), client: client)
            let offers = FamilyResume.offers(others, playing: detail.id, ownMs: Int(position * 1000), scope: scope)
            if FamilyResume.showsPrompt(asksForOwn: start == .ask, ownSec: position, offers: offers) || own != nil {
                isSwitching = false
                familyOffer = .none
                asksOwnMark = false
                state = .resumePrompt(positionSec: position, family: offers, own: own)
                return
            }
            await begin(at: position)
        } catch {
            fail(error)
        }
    }

    /// Makes `detail` the item being played: its file (the chosen version for the requested item),
    /// title, artwork and the transport bar's «Family».
    private func setItem(_ detail: ItemDetail, client: APIClient) throws {
        let chosen = detail.id == request.card.id ? request.fileId : nil
        guard let file = detail.files.first(where: { $0.id == chosen }) ?? detail.primaryFile else {
            throw PlayerError.nothingToPlay
        }
        item = detail
        self.file = file
        loadFamily(for: detail, client: client)
        card = detail.card
        durationSec = Double(file.durationMs ?? 0) / 1000
        metadata = Self.metadata(for: detail)
        loadArtwork(for: detail, client: client)
    }

    /// The other profiles' places in what is about to play (and, for `.series`, in the other episodes of its
    /// series), for the resume prompt. Nothing for `.none` (a start from the beginning, a family jump, the
    /// episode that follows by itself, a kid: the server lists nobody for a kid), on an older server, offline,
    /// or when the server is slow: the answer is not worth a wait.
    private func otherPlaces(of detail: ItemDetail, scope: FamilyOffer, wait: Duration, client: APIClient) async -> [FamilyMember] {
        guard let asked = Self.familyItem(of: detail, scope: scope) else { return [] }
        let request = askFamily(asked, client: client)
        // The request is left running past the wait: the transport bar may be waiting for it too.
        var answer: [FamilyMember]?
        var answered = false
        Task {
            answer = await request.value
            answered = true
        }
        _ = await waitUntil(timeout: wait, step: .milliseconds(20)) { answered }
        return answer ?? []
    }

    /// The item the prompt asks the family about, nil when it offers nobody.
    private static func familyItem(of detail: ItemDetail, scope: FamilyOffer) -> Int? {
        guard scope != .none, detail.kind == .movie || detail.kind == .episode else { return nil }
        return FamilyResume.askedItem(itemId: detail.id, kind: detail.kind, seriesId: detail.seriesId, scope: scope)
    }

    /// One request for an item's family per start, shared by the prompt and the transport bar.
    private func askFamily(_ itemId: Int, client: APIClient) -> Task<[FamilyMember]?, Never> {
        if let familyAsk, familyAsk.itemId == itemId { return familyAsk.task }
        let task = Task { try? await client.family(itemId: itemId) }
        familyAsk = (itemId, task)
        return task
    }

    /// A Family member's own mark in what is about to play: the movie's or episode's own (from its saved progress),
    /// else, when the app picked the episode (`.series`), the series' (the episode it was left at). nil for anyone
    /// else; the series' answer is not waited for long.
    private func ownMark(of detail: ItemDetail, saved: PlaybackProgress?, scope: FamilyOffer, client: APIClient) async -> OwnMarkReturn? {
        guard detail.kind == .movie || detail.kind == .episode else { return nil }
        if let back = OwnMarkReturn.library(saved, itemId: detail.id, seriesId: detail.seriesId) { return back }
        guard scope == .series, detail.kind == .episode, let seriesId = detail.seriesId else { return nil }
        let series = await withTaskGroup(of: PlaybackProgress?.self) { group in
            group.addTask { try? await client.progress(itemId: seriesId) }
            group.addTask {
                try? await Task.sleep(for: .seconds(Self.familyPatience))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        return OwnMarkReturn.library(series, itemId: seriesId, seriesId: seriesId)
    }

    /// How long the prompt waits for the family's answer before it goes on without it.
    private nonisolated static let familyPatience: Double = 3

    /// Starts a server session for the current file at `position` (file seconds).
    private func begin(at position: Double) async {
        guard let client, let coordinator, let item, let file else { return }
        requestedPosition = position
        startResolved = true
        if state != .playing { state = .preparing }
        dropStreamRequests()
        let previous = self.session
        self.session = nil
        await previous?.stop()
        await reporter?.stop()
        let audioIndex = preferences.audioIndex(for: file.audio)
        options = PlaybackOptions(
            quality: preferences.quality == .auto ? nil : preferences.quality,
            audioIndex: audioIndex,
            audioSrc: file.audio.first { $0.index == audioIndex && $0.external }?.src,
            enhanceDialogue: dialogueChoice
        )
        let session = VideoPlaybackSession(
            client: client,
            mediaKeys: coordinator.mediaKeyStore(for: client),
            fileId: file.id,
            caps: Self.caps,
            dataSaver: { DataSaver.isOn() }
        )
        await session.onEnded { [weak self] end in
            Task { @MainActor in
                switch end {
                case .expired:
                    self?.restart(reason: nil)
                case .unauthorized:
                    self?.fail(APIError.unauthorized(message: nil))
                }
            }
        }
        self.session = session
        do {
            let source = try await session.start(at: position, options: options)
            guard !isStopped else {
                await session.stop()
                return
            }
            isSuspended = false
            let reporter = PlaybackProgressReporter(client: client, itemId: item.id)
            self.reporter = reporter
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            upNext = nil
            upNextDeclined = false
            lastRecovery = nil
            timedNotice.clear()
            resetSkip(SkipTracker(segments: source.response.segments))
            apply(source)
            load(source)
            await reporter.start()
            isSwitching = false
            state = .playing
            showSubtitle(preferences.subtitle(for: menus.subtitles))
            prepareUpNext(after: item, client: client)
        } catch {
            fail(error)
        }
    }

    /// Movies and episodes play themselves; a series or season plays its next episode.
    private func playableItem(for card: Card, client: APIClient) async throws -> ItemDetail {
        let detail = try await client.item(id: card.id)
        switch detail.kind {
        case .series, .season:
            let episode = detail.next?.card
                ?? detail.seasons.lazy.flatMap(\.episodes).first?.card
            guard let episode else { throw PlayerError.nothingToPlay }
            return try await client.item(id: episode.id)
        default:
            return detail
        }
    }

    // MARK: - Stream changes

    /// Queues a track or quality change. Each request is built from every pick so far, so a
    /// quick audio pick then quality pick keeps both.
    private func requestOptions(_ change: (inout PlaybackOptions) -> Void) {
        var next = pendingOptions ?? options
        change(&next)
        pendingOptions = next
        timedNotice.clear()
        reload()
    }

    /// Asks for a new server session: after the HLS session expired (`reason == nil`), the player
    /// failed, the app came back from the background, or the user scrubbed outside the produced part
    /// of a growing playlist (`position`). A second failure within 30 s is shown as an error instead.
    private func restart(reason: Error?, at position: Double? = nil, play: Bool? = nil) {
        guard !isStopped, !isSuspended, state == .playing, session != nil else { return }
        if let reason {
            // The item and its notification report one failure.
            guard pendingRestart?.failed != true else { return }
            if let lastRecovery, Date().timeIntervalSince(lastRecovery) < 30 {
                fail(reason)
                return
            }
            lastRecovery = Date()
        }
        if let position { wantedPosition = position }
        pendingRestart = PendingRestart(play: play, failed: reason != nil || pendingRestart?.failed == true)
        reload()
    }

    /// The one way a stream on screen is replaced: a single request at a time for what was asked
    /// for last. Where to stand and whether to play are read when its answer is in, so what the
    /// viewer does while it loads is kept.
    private func reload() {
        isSwitching = true
        guard !isReloading else { return }
        isReloading = true
        playPressed = nil
        let asked = streamGeneration
        Task {
            let generation = await runReloads(for: asked)
            isReloading = false
            // another file opened meanwhile looks after its own spinner
            if generation == streamGeneration { isSwitching = false }
        }
    }

    /// Replaces the stream (§5.4: the server drops the old HLS session) until nothing more is asked
    /// for. Returns the generation it last worked for.
    private func runReloads(for asked: Int) async -> Int {
        var generation = asked
        while !isStopped, !isSuspended, state == .playing, let session {
            if pendingOptions == options { pendingOptions = nil }
            guard pendingOptions != nil || pendingRestart != nil else { break }
            // only where there is work: another file's spinner is not this loop's to end
            generation = streamGeneration
            let wanted = pendingOptions ?? options
            let position = wantedPosition ?? currentFilePosition ?? requestedPosition
            do {
                let fresh = try await session.start(at: position, options: wanted)
                guard generation == streamGeneration else { continue }
                guard !isStopped, !isSuspended, state == .playing else { break }
                options = wanted
                var target = wantedPosition ?? currentFilePosition ?? position
                if !fresh.canSeekInPlayer(toFilePosition: target) {
                    // A growing stream begins where it was asked for: a seek made since asks once more.
                    if let seek = wantedPosition, seek != position {
                        pendingRestart = pendingRestart ?? PendingRestart()
                        continue
                    }
                    target = position
                }
                let playing = player.timeControlStatus != .paused || pendingSeek?.autoplay == true
                let play = pendingRestart?.failed == true || (playPressed ?? pendingRestart?.play ?? playing)
                wantedPosition = nil
                pendingRestart = nil
                playPressed = nil
                apply(fresh)
                load(PlaybackSource(response: fresh.response, url: fresh.url, startPosition: target), autoplay: play)
            } catch is CancellationError {
                // The session was stopped (closing, the background, another file): the loop's conditions decide.
                continue
            } catch {
                guard !isStopped else { break }
                guard generation == streamGeneration else { continue }
                // A request without a new pick is a recovery or a seek: there is nothing to stay with.
                guard wanted != options else {
                    fail(error)
                    break
                }
                // Only the failed pick is undone: one made while it was asked for is asked for next.
                pendingOptions = pendingOptions?.dropping(wanted, keeping: options)
                if pendingOptions == options { pendingOptions = nil }
                if let message = appState?.message(for: error) { timedNotice.show(message) }
                // The old stream stays: a seek made meanwhile is done in it, or asks for one that reaches it.
                // With another pick to ask for, the new stream stands there.
                if pendingOptions == nil, pendingRestart == nil, let seek = wantedPosition, let source {
                    if source.canSeekInPlayer(toFilePosition: seek) {
                        wantedPosition = nil
                        player.seek(to: CMTime(seconds: source.playerTime(filePosition: seek), preferredTimescale: 600),
                                    toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: { _ in })
                    } else {
                        pendingRestart = PendingRestart(play: true)
                    }
                }
            }
        }
        return generation
    }

    private func dropStreamRequests() {
        streamGeneration += 1
        pendingOptions = nil
        pendingRestart = nil
        wantedPosition = nil
    }

    /// «Start Over»: the film from its beginning, playing, as a seek there that the stream on screen cannot make.
    func startOver() {
        guard canStartOver else { return }
        restart(reason: nil, at: 0, play: true)
    }

    /// Decides where a transport-bar seek goes. A growing (EVENT) playlist only covers
    /// what the server has produced since its start, so a seek outside it asks the server
    /// for a new session at the target (`replaceSession`, §5.4) and the player stays put
    /// until that stream loads.
    func resolveUserSeek(from oldTime: CMTime, to targetTime: CMTime) -> CMTime {
        guard let source, targetTime.isNumeric else { return targetTime }
        let target = source.filePosition(playerTime: targetTime.seconds)
        let wanted = min(max(0, target), max(0, durationSec - 1))
        // The stream on screen is on its way out: the latest target is where the next one stands.
        if isReloading {
            wantedPosition = wanted
            return oldTime
        }
        guard source.mode.isHLS else { return targetTime }
        if source.canSeekInPlayer(toFilePosition: target) { return targetTime }
        let seekable = player.currentItem?.seekableTimeRanges.map(\.timeRangeValue) ?? []
        if target >= source.timelineOffset, seekable.contains(where: { $0.containsTime(targetTime) }) {
            return targetTime
        }
        restart(reason: nil, at: wanted, play: true)
        return oldTime
    }

    /// Takes the server's view of the stream: duration, tracks and applied choices.
    private func apply(_ source: PlaybackSource) {
        self.source = source
        let response = source.response
        if response.durationMs > 0 { durationSec = Double(response.durationMs) / 1000 }
        let audio = response.audio.isEmpty ? (file?.audio ?? []) : response.audio
        let subtitles = response.subtitles.isEmpty ? (file?.subs ?? []) : response.subtitles
        let burned = response.burnedSubtitle
        menus = PlayerMenuState(
            // Each cleaned voice-over right under the track it was made from (as on the web).
            audio: AudioTrack.menuOrder(audio),
            audioIndex: audio.isEmpty ? nil : response.audioIndex,
            subtitles: subtitles.filter { $0.isText || $0.burnIn },
            subtitleIndex: burned ?? (menus.subtitleIndex.flatMap { index in
                subtitles.contains { $0.index == index && $0.isText } ? index : nil
            }),
            quality: VideoQuality(rawValue: response.quality.selected) ?? options.quality ?? .auto,
            appliedQuality: response.quality.applied,
            dataSaver: preferences.dataSaver,
            autoSkip: menuAutoSkip,
            family: menus.family,
            familyReturn: menus.familyReturn,
            dialogue: response.dialogue
        )
    }

    // MARK: - Subtitles

    private func showSubtitle(_ track: SubtitleTrack?) {
        subtitleTask?.cancel()
        cues = []
        subtitleText = nil
        let burned = (pendingOptions ?? options).burnSubtitle
        menus.subtitleIndex = track?.index
        guard let track else {
            if burned != nil { restream(burning: nil) }
            return
        }
        if track.burnIn {
            restream(burning: track.index)
            return
        }
        if burned != nil { restream(burning: nil) }
        guard let path = track.url, let client else { return }
        subtitleTask = Task { [weak self] in
            do {
                // A track the server is still extracting comes in parts: show the cues so far, ask for the rest.
                try await client.followSubtitle(path: path, onPart: { [weak self] part in
                    let text = part.text
                    let cues = await Task.detached { WebVTT.parse(text) }.value // a film's cues: not on the main actor
                    guard !Task.isCancelled, let self else { return false }
                    return await self.showCues(cues)
                })
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.menus.subtitleIndex = nil
                self.timedNotice.show(String(localized: "Subtitles could not be loaded.", bundle: .localized))
            }
        }
    }

    private func showCues(_ cues: [SubtitleCue]) -> Bool {
        self.cues = cues
        updateSubtitle()
        return true
    }

    private func restream(burning index: Int?) {
        requestOptions { $0.burnSubtitle = index }
    }

    private func updateSubtitle() {
        guard !cues.isEmpty, let position = currentFilePosition else {
            if subtitleText != nil { subtitleText = nil }
            return
        }
        let text = WebVTT.cue(at: position, in: cues)?.text
        if text != subtitleText { subtitleText = text }
    }

    // MARK: - Up Next

    private func prepareUpNext(after item: ItemDetail, client: APIClient) {
        guard item.kind == .episode, let seriesId = item.seriesId else { return }
        let task = Task { [weak self] in
            guard let series = try? await client.item(id: seriesId),
                  let next = UpNext.episode(after: item.id, in: series.seasons)
            else { return }
            var image: UIImage?
            // The next episode's own still first; the series' backdrop or poster otherwise.
            for path in next.card.wideArtwork where !path.isEmpty && image == nil {
                guard let url = client.urls.image(path, width: 800) else { continue }
                image = await ImagePipeline.shared.image(for: url, headers: client.authorizationHeaders(for: url), maxPixelSize: 800)
            }
            guard !Task.isCancelled, let self, self.item?.id == item.id else { return }
            let label = String(localized: "S\(next.seasonNo), E\(next.episodeNo)", bundle: .localized)
            self.upNext = UpNextOffer(
                episode: next,
                title: next.card.title.isEmpty ? label : "\(label) · \(next.card.title)",
                overview: next.overview ?? "",
                image: image
            )
            self.attachProposal()
        }
        sideTasks.append(task)
    }

    /// Hands the offer to the current player item as its next-content proposal; the
    /// player view presents it at the transition time.
    private func attachProposal() {
        guard let offer = upNext, !upNextDeclined, let source, let playerItem = player.currentItem,
              let fileTime = proposalFileTime
        else { return }
        let playerTime = source.playerTime(filePosition: fileTime)
        guard playerTime > 0 else { return }
        let proposal = AVContentProposal(
            contentTimeForTransition: CMTime(seconds: playerTime, preferredTimescale: 600),
            title: offer.title,
            previewImage: offer.image
        )
        // Autoplay happens when the episode ends (`playbackEnded`), not on a system timer.
        proposal.automaticAcceptanceInterval = 0
        playerItem.nextContentProposal = proposal
    }

    /// When the next episode is offered, in file seconds: at the credits when the file has
    /// them («Следующая серия»), unless «Пропускать сам» goes on from them by itself;
    /// otherwise 25 s before the end.
    private var proposalFileTime: Double? {
        if let credits = skip.credits,
           !(autoSkip.credits && !SkipSegments.postCreditsScene(credits, durationSec: durationSec)) {
            return credits.startSec
        }
        return UpNext.proposalTime(durationSec: durationSec)
    }

    /// Ends the current episode: final progress, watched mark when finished, and
    /// release of the server session.
    private func finishCurrent(atEnd: Bool) async {
        guard let item else { return }
        upNext = nil
        let position = atEnd ? durationSec : (currentFilePosition ?? durationSec)
        player.pause()
        await saveFinalPosition(atEnd: atEnd)
        teardownPlayerItem()
        reporter = nil
        await session?.stop()
        session = nil
        if UpNext.isFinished(positionSec: position, durationSec: durationSec) {
            try? await client?.setWatched(itemId: item.id, true)
        }
    }

    /// The current item offers nothing any more. The system player presents the proposal of an item
    /// that plays to its end, also while the panel is being dismissed, and then aborts the app.
    private func withdrawProposal() {
        player.currentItem?.nextContentProposal = nil
    }

    /// On to the offered episode, through the Up Next panel when it is on screen.
    private func goNext() {
        withdrawProposal()
        proposalController?.dismissContentProposal(for: .accept, animated: true, completion: nil)
        acceptUpNext()
    }

    private func playbackEnded() {
        withdrawProposal()
        if upNext != nil, !upNextDeclined, preferences.autoplayNext {
            goNext()
            return
        }
        Task {
            await finishCurrent(atEnd: true)
            didFinish = true
        }
    }

    // MARK: - Family

    @ObservationIgnored private var familyAsk: (itemId: Int, task: Task<[FamilyMember]?, Never>)?

    /// The other profiles who are somewhere in this movie or episode, for the transport bar's
    /// «Family» (a kid is not asked: the server lists nobody for a kid).
    private func loadFamily(for item: ItemDetail, client: APIClient) {
        familyHold = nil
        menus.family = []
        menus.familyReturn = nil
        guard item.kind == .movie || item.kind == .episode, appState?.currentUser?.isKid != true else { return }
        let request = askFamily(item.id, client: client)
        let task = Task { [weak self] in
            guard let members = await request.value, !Task.isCancelled,
                  let self, self.item?.id == item.id
            else { return }
            self.menus.family = members.filter { $0.hasPlace(in: item.id) }
        }
        sideTasks.append(task)
    }

    /// «Family» → a profile: the player goes to where it is. Until it plays on there this profile
    /// keeps the position it came from (it is what is saved), and «Back to …» returns to it.
    func peek(at member: FamilyMember) {
        guard state == .playing, !isSwitching, let now = currentFilePosition else { return }
        let target = Double(member.positionMs) / 1000
        // from one peek to another: the place before the first one stays the one to go back to
        let before = familyHold?.position ?? now
        familyHold = FamilyHold(position: before, target: target, since: ProcessInfo.processInfo.systemUptime)
        menus.familyReturn = PlaybackTime.clock(before)
        seekFile(to: target)
    }

    /// «Back to 12:40»: to the place before the peek, which is the one that was saved all along.
    func returnFromFamily() {
        guard let hold = familyHold else { return }
        familyHold = nil
        menus.familyReturn = nil
        seekFile(to: hold.position)
    }

    /// The position this profile saves: the player's own, or while a peeked place is held the
    /// one before it.
    private func positionToSave() -> Double? {
        // While a stream is on its way to a seek's target, that is where the viewer is.
        if let wantedPosition, source != nil { return familyHold?.position ?? wantedPosition }
        guard let now = currentFilePosition else { return nil }
        guard var hold = familyHold else { return now }
        let saved = hold.saved(now: now, clock: ProcessInfo.processInfo.systemUptime)
        if saved.release {
            familyHold = nil
            menus.familyReturn = nil
        } else {
            familyHold = hold
        }
        return saved.position
    }

    // MARK: - Skip segments

    /// The transport bar appeared or went: a skip pill past its first 8 s shows only with it.
    func setControlsVisible(_ visible: Bool) {
        controlsVisible = visible
        updateSkip()
    }

    /// The skip pill on screen was pressed.
    func pressSkip() {
        switch skipPill {
        case .skip(_, _, let action)?:
            switch action {
            case .seek(let position): seekFile(to: position)
            case .next: goNext()
            case .end: playbackEnded()
            }
        case .next?:
            // The countdown may have taken it a moment ago: once only.
            if skip.takeNext() { goNext() }
        case nil:
            break
        }
    }

    /// «Вернуть»: back to the start of the recap or intro skipped by itself (it is not
    /// skipped again in this file).
    func undoSkip() {
        guard let note = skipNote?.note else { return }
        skipNote = nil
        seekFile(to: note.backSec)
        updateSkip()
    }

    /// Turns «Пропускать сам» on or off for one kind: for this player at once, and for the
    /// profile on the server (every device), sending only that kind. An older server or a
    /// locked kid profile refuses: the choice then holds for this player only.
    func setAutoSkip(_ kind: String, _ on: Bool) {
        autoSkip.set(kind, on)
        refreshAutoSkipMenu()
        attachProposal()
        guard let client else { return }
        Task { _ = try? await client.setAutoSkip(kind, on) }
    }

    /// Asks for the profile's «Пропускать сам» once per player screen.
    private func loadAutoSkip() {
        guard let client else { return }
        let task = Task { [weak self] in
            guard let prefs = try? await client.playbackPrefs(), !Task.isCancelled, let self else { return }
            self.autoSkip = prefs.autoSkip
            self.refreshAutoSkipMenu()
            self.attachProposal()
        }
        sideTasks.append(task)
    }

    /// The «Пропускать сам» menu: only for a file with segments.
    private var menuAutoSkip: AutoSkip? {
        skip.hasSegments ? autoSkip : nil
    }

    private func refreshAutoSkipMenu() {
        let value = menuAutoSkip
        if menus.autoSkip != value { menus.autoSkip = value }
    }

    /// Seeks to a file position the way a transport-bar seek goes (a new session outside
    /// a growing playlist).
    private func seekFile(to position: Double) {
        guard let source, player.currentItem != nil else { return }
        let target = CMTime(seconds: source.playerTime(filePosition: position), preferredTimescale: 600)
        let resolved = resolveUserSeek(from: player.currentTime(), to: target)
        guard resolved == target else { return }
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Starts the skip state afresh for another file (or none: the old file's is dropped).
    private func resetSkip(_ tracker: SkipTracker) {
        skip = tracker
        skipPill = nil
        skipNote = nil
        skipOverlay = SkipOverlay()
    }

    /// The credits' Up Next panel is on screen or about to be: the «Next Episode» pill leaves it.
    private func upNextPanelShows(at position: Double) -> Bool {
        if proposalController != nil { return true }
        guard let credits = skip.credits, upNextAtCredits, !upNextDeclined else { return false }
        return SkipSegments.upNextPanelPending(
            position: position, creditsStartSec: credits.startSec,
            proposalAttached: player.currentItem?.nextContentProposal != nil
        )
    }

    /// Steps the skip state at the current position (every 0.25 s) and runs what
    /// «Пропускать сам» does by itself. Not while another file or stream is being prepared:
    /// the position then is the old file's.
    private func updateSkip() {
        guard state == .playing, !isStopped, !isSwitching, !isReloading, pendingSeek == nil,
              skip.hasSegments, source != nil, let position = currentFilePosition
        else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let step = skip.step(
            time: position, now: now, playing: player.timeControlStatus == .playing,
            durationSec: durationSec, hasNext: upNext != nil,
            autoplayNext: preferences.autoplayNext, autoSkip: autoSkip
        )
        skipPill = step.pill
        switch step.auto {
        case .skipped(let target, let note)?:
            skipNote = (note, now + SkipSegments.skippedNoteSec)
            seekFile(to: target)
        case .next?:
            goNext()
        case .end?:
            playbackEnded()
        case nil:
            break
        }
        // It went on to the next episode just now: its state is already dropped.
        if isSwitching { return }
        if let until = skipNote?.until, now >= until { skipNote = nil }
        var overlay = SkipOverlay(note: skipNote?.note.kind)
        var button: SkipOverlay.Button?
        if case .skip(let kind, _, _)? = step.pill, step.pill?.isShown(controlsVisible: controlsVisible) == true {
            button = .skip(kind: kind)
        } else if case .next? = step.pill, !upNextPanelShows(at: position) {
            // Inside the credits whatever way playback got there (resume, a seek, autoplay off):
            // the system panel only comes at the credits' start.
            button = .next
        } else if skipNote != nil {
            button = .undo
        }
        // The system hides the contextual actions while the transport bar is up: there the
        // pill is a button of the bar instead.
        if controlsVisible {
            overlay.barButton = button
        } else {
            overlay.button = button
        }
        if overlay != skipOverlay { skipOverlay = overlay }
    }

    // MARK: - Player item

    private func load(_ source: PlaybackSource, autoplay: Bool = true) {
        teardownPlayerItem()
        let playerItem = AVPlayerItem(asset: Self.asset(for: source, client: client))
        playerItem.externalMetadata = metadata
        let itemID = ObjectIdentifier(playerItem)
        let seek = source.initialPlayerSeek
        // Seeking and playing wait for `readyToPlay`: a seek sent earlier can be dropped,
        // and until it lands the player's time is not the resume position.
        pendingSeek = seek > 0 ? (itemID, seek, autoplay) : nil
        player.replaceCurrentItem(with: playerItem)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.recordPosition()
                self?.updateSubtitle()
                self?.updateSkip()
            }
        }
        let center = NotificationCenter.default
        notificationObservers = [
            center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: playerItem, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.playbackEnded() }
            },
            center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: playerItem, queue: .main) { [weak self] note in
                let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                Task { @MainActor in self?.itemFailed(itemID, error: error) }
            },
        ]
        keyValueObservers = [
            playerItem.observe(\.status, options: [.new]) { [weak self] item, _ in
                let status = item.status
                let error = item.error
                Task { @MainActor in
                    switch status {
                    case .readyToPlay: self?.itemReady(itemID)
                    case .failed: self?.itemFailed(itemID, error: error)
                    default: break
                    }
                }
            },
            player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
                let paused = player.timeControlStatus == .paused
                Task { @MainActor in
                    guard let self else { return }
                    if self.isPaused != paused { self.isPaused = paused }
                    // a failed item stops by itself: that is not a press
                    if self.isReloading, self.player.currentItem?.status != .failed { self.playPressed = !paused }
                    if paused { self.flushProgress() }
                }
            },
        ]
        attachProposal()
        if autoplay, pendingSeek == nil { player.play() }
    }

    /// The media-key URL needs no headers for direct play and complete (VOD) playlists.
    /// A growing (EVENT) playlist lists segments without the key, so every request of
    /// that asset carries the Bearer header instead (§5.4).
    static func asset(for source: PlaybackSource, client: APIClient?) -> AVURLAsset {
        guard source.mode.isHLS, !source.response.hlsComplete, let client else {
            return AVURLAsset(url: source.url)
        }
        return AVURLAsset(url: source.url, options: ["AVURLAssetHTTPHeaderFieldsKey": client.authorizationHeaders(for: source.url)])
    }

    private func isCurrentItem(_ id: ObjectIdentifier) -> Bool {
        player.currentItem.map(ObjectIdentifier.init) == id
    }

    /// Performs the initial seek once the item can seek, then starts playing.
    private func itemReady(_ id: ObjectIdentifier) {
        guard let pending = pendingSeek, pending.item == id, isCurrentItem(id) else { return }
        player.seek(
            to: CMTime(seconds: pending.playerTime, preferredTimescale: 600),
            toleranceBefore: .zero, toleranceAfter: .zero
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, let pending = self.pendingSeek, pending.item == id else { return }
                self.pendingSeek = nil
                if pending.autoplay, self.isCurrentItem(id), !self.isStopped { self.player.play() }
            }
        }
    }

    /// The item and its "failed to play to end" notification usually both report one
    /// failure; only the first signal for the current item starts a recovery.
    private func itemFailed(_ id: ObjectIdentifier, error: Error?) {
        guard isCurrentItem(id) else { return }
        restart(reason: error ?? PlayerError.playbackFailed)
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
        pendingSeek = nil
        subtitleText = nil
    }

    #if DEBUG
    /// The player's file position, for the UI tests' clock probe.
    var filePositionForTests: Double? { currentFilePosition }
    #endif

    /// The file position of the player, if it has one.
    private var currentFilePosition: Double? {
        guard let source, player.currentItem != nil else { return nil }
        if pendingSeek != nil { return source.startPosition }
        let time = player.currentTime().seconds
        guard time.isFinite, player.currentItem != nil else { return nil }
        return source.filePosition(playerTime: time)
    }

    /// Hands the current file position to the progress reporter.
    private func recordPosition() {
        guard let reporter, let position = positionToSave() else { return }
        let durationMs = Int(durationSec * 1000)
        Task { await reporter.update(positionMs: Int(position * 1000), durationMs: durationMs) }
    }

    /// Writes the last position (the full duration when the video played to its end)
    /// and stops periodic reporting.
    private func saveFinalPosition(atEnd: Bool) async {
        guard let reporter else { return }
        let durationMs = Int(durationSec * 1000)
        if atEnd, durationMs > 0 {
            await reporter.update(positionMs: durationMs, durationMs: durationMs)
        } else if let position = positionToSave() {
            await reporter.update(positionMs: Int(position * 1000), durationMs: durationMs)
        }
        await reporter.stop()
    }

    /// Shows the error and releases everything that would keep running behind it: the
    /// HLS session (one of the profile's two), the progress timer and the player item.
    /// The last position is saved and kept for Try Again.
    private func fail(_ error: Error) {
        guard !Task.isCancelled, !isStopped else { return }
        isSwitching = false
        player.pause()
        if let position = wantedPosition ?? currentFilePosition { requestedPosition = position }
        dropStreamRequests()
        let message = appState?.message(for: error)
        let reporter = self.reporter
        self.reporter = nil
        let session = self.session
        let positionMs = Int(requestedPosition * 1000)
        let durationMs = Int(durationSec * 1000)
        let hadStarted = source != nil
        teardownPlayerItem()
        source = nil
        Task {
            if let reporter {
                if hadStarted { await reporter.update(positionMs: positionMs, durationMs: durationMs) }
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

    /// Title, context line, description and genre for the player's info panel.
    static func metadata(for item: ItemDetail) -> [AVMetadataItem] {
        var items = [metadataItem(.commonIdentifierTitle, item.title)]
        // An episode's subtitle is its series and number; a movie's or series' is its genres, which the
        // panel would show in place of the title.
        if item.kind == .episode, !item.subtitle.isEmpty {
            items.append(metadataItem(.iTunesMetadataTrackSubTitle, item.subtitle))
        }
        if !item.overview.isEmpty {
            items.append(metadataItem(.commonIdentifierDescription, item.overview))
        }
        if let genre = item.genres.first {
            items.append(metadataItem(.quickTimeMetadataGenre, genre))
        }
        if let rating = item.rating, !rating.isEmpty {
            items.append(metadataItem(.iTunesMetadataContentRating, rating))
        }
        return items
    }

    /// Adds the poster (or backdrop) to the info panel once it has loaded.
    private func loadArtwork(for item: ItemDetail, client: APIClient) {
        let path = item.poster.isEmpty ? item.backdrop : item.poster
        guard !path.isEmpty, let url = client.urls.image(path, width: 800) else { return }
        let task = Task { [weak self] in
            guard let image = await ImagePipeline.shared.image(for: url, headers: client.authorizationHeaders(for: url), maxPixelSize: 800),
                  let data = image.jpegData(compressionQuality: 0.85),
                  !Task.isCancelled, let self, self.item?.id == item.id
            else { return }
            let artwork = AVMutableMetadataItem()
            artwork.identifier = .commonIdentifierArtwork
            artwork.value = data as NSData
            artwork.dataType = kCMMetadataBaseDataType_JPEG as String
            artwork.extendedLanguageTag = "und"
            self.metadata.append(artwork)
            self.player.currentItem?.externalMetadata = self.metadata
        }
        sideTasks.append(task)
    }

    private static func metadataItem(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = identifier
        item.value = value as NSString
        item.extendedLanguageTag = "und"
        return item
    }

    private static var caps: DeviceCaps { PlayerDevice.caps }
}

/// What the transport-bar menus show and which entries are selected.
struct PlayerMenuState: Equatable {
    var audio: [AudioTrack] = []
    var audioIndex: Int?
    /// Text tracks (side-loaded) and image tracks (burned in by the server).
    var subtitles: [SubtitleTrack] = []
    var subtitleIndex: Int?
    var quality: VideoQuality = .auto
    /// What the server uses, e.g. "original" or "720".
    var appliedQuality: String = "original"
    /// «Экономия трафика» is on: the stream plays at 480p whatever the pick says, so the quality menu shows
    /// 480p and no other row.
    var dataSaver = false
    /// «Пропускать сам», nil when the menu is not offered.
    var autoSkip: AutoSkip?
    /// «Family»: the other profiles with a place in what plays (empty: no menu).
    var family: [FamilyMember] = []
    /// «Back to 12:40» while a peeked place is held: the place before the peek.
    var familyReturn: String?
    /// «Enhance Dialogue» of the track that plays; nil: no switch.
    var dialogue: PlayDialogue?
}

/// The skip pills over the video: a skip pill or «Вернуть» (one contextual action of the
/// player, or a button of its transport bar while that is up) and the note of an
/// automatic skip.
struct SkipOverlay: Equatable {
    enum Button: Equatable {
        /// «Пропустить пересказ / вступление / титры».
        case skip(kind: String)
        /// «Следующая серия» at the credits of an episode with a next one.
        case next
        /// «Вернуть» after an automatic skip.
        case undo
    }

    /// The kind of segment skipped by itself, while its note shows.
    var note: String?
    /// The contextual action over the video (the transport bar hidden).
    var button: Button?
    /// The same pill as a button of the transport bar, while the bar is up.
    var barButton: Button?
}

extension AutoSkip {
    mutating func set(_ kind: String, _ on: Bool) {
        switch kind {
        case SkipSegments.recap: recap = on
        case SkipSegments.intro: intro = on
        case SkipSegments.credits: credits = on
        default: break
        }
    }
}

enum PlayerError: LocalizedError {
    case nothingToPlay
    case playbackFailed

    var errorDescription: String? {
        switch self {
        case .nothingToPlay:
            return String(localized: "There is no playable file for this item.", bundle: .localized)
        case .playbackFailed:
            return String(localized: "The video stopped playing. Check the connection to the server and try again.", bundle: .localized)
        }
    }
}
