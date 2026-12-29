import AVFoundation
import AntresolKit
import Foundation
import MediaPlayer
import Observation
import os
import UIKit

/// The live player of a channel («ТВ»): starts the channel's stream (waiting while the server
/// starts its encoder), plays it at the live edge and zaps through the list it was opened from
/// (all, favourites or a theme), or to a channel picked in the mini-guide. The channel's guide
/// and the list refresh every 30 s.
///
/// TV is TV: every request goes through `ChannelService`; nothing here reports progress, saves a
/// resume point, marks anything watched or scrobbles, and audio and subtitle picks live in this
/// session only. The writes are the star (favourites) and the last channel (on tune-in).
///
/// An external channel (an admin's M3U / Xtream source) plays the provider's URL directly, with
/// the headers its playlist asked for; only the server's redirect form carries the media key. A
/// source that fails, ends at once or does not start in 20 s gives way to the next fallback; when
/// none plays, the failure shows once (no retry loop). Zapping never goes black: the new channel
/// loads into the second player while the first holds its last frame, and they swap on the new
/// picture's first frame.
@MainActor
@Observable
final class LivePlayerModel {
    enum State: Equatable {
        /// Asking the server for the stream, or waiting for its first frame;
        /// `isStarting` once the server said the channel is starting.
        case connecting(isStarting: Bool)
        case playing
        case failed(String)
    }

    private(set) var state: State = .connecting(isStarting: false)
    private(set) var channel: Channel
    /// Every channel the profile sees, in the server's order.
    private(set) var channels: [Channel]
    /// The list the player was opened from, or the category picked in the channel list's
    /// category column: channel up / down stays inside it.
    private(set) var filter: ChannelFilter
    /// The server's categories, which name `filter` (the mini-guide's title).
    private(set) var categories: [ChannelCategory]
    private(set) var guide: ChannelGuide?
    /// The options row (star, audio, subtitles, channels) under the banner has focus.
    private(set) var showsControls = false
    /// The audio or subtitle list opened from the options row.
    var openMenu: TrackMenuKind? {
        didSet {
            if openMenu != nil, openMenu != oldValue { menuOpenings += 1 }
        }
    }
    /// Counts the openings of a list: the list takes focus on each one.
    private(set) var menuOpenings = 0
    /// The profile's audio and subtitle defaults.
    private(set) var prefs = PlaybackPrefs()
    /// The viewer's picks of this session on own channels (never sent anywhere).
    private(set) var selection = LiveTrackSelection()
    /// The viewer's picks on the external channel on screen (kept per channel on the device).
    private(set) var externalSelection = LiveTrackSelection()
    /// The picks in force for the channel on screen.
    private var activeSelection: LiveTrackSelection { channel.external ? externalSelection : selection }
    /// The renditions the stream on screen offers (HLS NAME and language).
    private(set) var audioOptions: [StreamOption] = []
    private(set) var subtitleOptions: [StreamOption] = []
    /// The subtitle cue on screen. The player's own rendering is off: the view draws it,
    /// lifted above the banner while that is up.
    private(set) var subtitleText: String?
    /// The channel banner (logo, what is on, next) is up.
    private(set) var showsInfo = true
    /// The channel list (TiviMate's, over the left of the picture) is up; the channel keeps playing.
    private(set) var showsGuide = false
    /// The list's category column has focus (Left in the list, Right back).
    private(set) var showsCategories = false
    /// Counts the openings of the channel list: it takes focus on the channel on screen each time.
    private(set) var listOpenings = 0
    /// The channel watched before this one («Предыдущий канал»), nil until a switch.
    private(set) var previousChannel: Channel?
    /// How the stream on screen arrives (the banner's quiet line).
    private(set) var playbackPath: LivePlaybackPath?
    /// The stream plays without a sound this device decodes (every source tried).
    private(set) var audioNote: String?
    /// The on-screen number pad is up.
    private(set) var showsNumberPad = false
    private(set) var isPaused = false
    /// The previous channel's last frame is on screen while the new channel starts.
    private(set) var isHoldingFrame = false
    /// Which of `players` / `layers` is on screen.
    private(set) var front = 0

    /// Two players and their layers: the one on screen and the one a zap loads into.
    let players = [AVPlayer(), AVPlayer()]
    let layers: [AVPlayerLayer]

    private var player: AVPlayer { players[front] }

    @ObservationIgnored private weak var appState: AppState?
    @ObservationIgnored private weak var coordinator: PlaybackCoordinator?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var swapTask: Task<Void, Never>?
    /// Per player: the observers of its current item.
    @ObservationIgnored private var keyValueObservers: [[NSKeyValueObservation]] = [[], []]
    @ObservationIgnored private var notificationObservers: [[NSObjectProtocol]] = [[], []]
    @ObservationIgnored private var nowPlaying = LiveNowPlaying()
    /// Per player: the legible output of its item and its delegate.
    @ObservationIgnored private var legibleReceivers: [LiveLegibleReceiver?] = [nil, nil]
    @ObservationIgnored private var isStopped = false
    @ObservationIgnored private var zapPacing = ZapPacing()
    @ObservationIgnored private var service: ChannelService?
    /// The programme the tracks were last chosen for.
    @ObservationIgnored private var tracksProgram: String?
    /// Per player: the renditions of its master playlist (read while the channel starts),
    /// which tell AVFoundation's options apart.
    @ObservationIgnored private var renditions = [LiveRenditions(), LiveRenditions()]

    /// An external channel: the sources this platform plays, in order, and the one tried.
    @ObservationIgnored private(set) var externalSources: [StreamSource] = []
    @ObservationIgnored private(set) var externalAttempt = 0
    @ObservationIgnored private var externalPlayingSince: Date?
    @ObservationIgnored private var externalWatch: Task<Void, Never>?
    @ObservationIgnored private let trackMemory = ExternalTrackMemory()
    /// The external sources that played badly here (an error, no sound, a stall): tried last.
    @ObservationIgnored private let sourceMemory = ExternalSourceMemory()
    /// The attempts of this opening that played without sound.
    @ObservationIgnored private var silentAttempts: Set<Int> = []
    /// The attempt kept on screen although silent (nothing better played).
    @ObservationIgnored private var acceptedSilent: Int?
    @ObservationIgnored private var audioCheck: Task<Void, Never>?
    @ObservationIgnored private var stallWatch: Task<Void, Never>?
    /// Reopenings after a stall on this channel (bounded, so a dead stream does not loop).
    @ObservationIgnored private var stalls = StallRecoveries()
    @ObservationIgnored private let preferences = PlayerPreferences()

    /// «Качество» of our own channels: the film player's choice (saved, shared with it).
    private(set) var quality: VideoQuality = PlayerPreferences().quality
    /// What the server applies for `quality` here («Авто (720p)» away from home).
    private(set) var appliedQuality: String?
    /// The external stream's picture sizes (its master's variants), per slot.
    private(set) var externalVariants = [StreamVariants(), StreamVariants()]
    /// The height an external channel is capped at, per channel, this session; none is «Авто».
    @ObservationIgnored private var externalCaps: [Int: Int] = [:]
    /// How long an external source may take to start before the next one is tried.
    private static let externalStartTimeout: Duration = .seconds(20)
    /// How long a started stream may wait for data before it is treated as stuck.
    static let stallTimeout: Duration = .seconds(8)
    /// How long after the first frame the audio tracks are looked at.
    private static let audioCheckDelay: Duration = .seconds(3)

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Antresol", category: "live")

    /// How long the banner stays up after a change.
    private static let infoDuration: Duration = .seconds(5)
    /// How long a ready item may wait for its layer's first frame before it is shown anyway.
    private static let firstFrameGrace: Duration = .milliseconds(1500)

    init(request: PlaybackCoordinator.LiveRequest) {
        channel = request.channel
        filter = request.filter
        categories = request.categories
        // The list's order as the server sent it (favourites first when the profile wants
        // them so): channel up / down goes down that list, as the rows on the TV page.
        var channels = request.channels
        if !channels.contains(where: { $0.id == request.channel.id }) {
            channels.append(request.channel)
        }
        self.channels = channels
        externalSelection = ExternalTrackMemory().selection(for: request.channel.id)
        layers = players.map { player in
            let layer = AVPlayerLayer(player: player)
            layer.videoGravity = .resizeAspect
            return layer
        }
    }

    /// What is on now and next: from the guide, else from the channel list.
    func onAir(at date: Date) -> (now: ChannelProgram?, next: ChannelProgram?) {
        if let guide, guide.channel.id == channel.id, !guide.programs.isEmpty {
            return guide.onAir(at: date)
        }
        return (channel.program(at: date), channel.upNext(at: date))
    }

    /// What channel up / down and the mini-guide go through: the list the player was opened
    /// from, in its order (the current channel kept in its place).
    var zapList: [Channel] {
        filter.zapList(channels, current: channel)
    }

    // MARK: - Lifecycle

    func start(appState: AppState, coordinator: PlaybackCoordinator) {
        self.appState = appState
        self.coordinator = coordinator
        for player in players {
            player.allowsExternalPlayback = true
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        service = appState.client.map(ChannelService.init(client:))
        nowPlaying.begin(client: appState.client)
        open()
        refreshAppliedQuality()
        Task { [weak self] in
            guard let prefs = try? await self?.service?.playbackPrefs() else { return }
            self?.prefs = prefs
            // the stream may have started before the profile's languages came: choose again
            self?.applyTracks(force: true)
        }
        // Ends with the model: `stop()` cancels it, and a model released without `stop()` ends it
        // here (`self?.refresh()` is nil), instead of the loop waking every 30 s for nothing.
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                guard await self?.refresh() != nil else { return }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true
        startTask?.cancel()
        refreshTask?.cancel()
        hideTask?.cancel()
        swapTask?.cancel()
        externalWatch?.cancel()
        audioCheck?.cancel()
        stallWatch?.cancel()
        teardown(0)
        teardown(1)
        nowPlaying.end()
    }

    /// Starts the current channel again (Try Again).
    func retry() {
        stalls = StallRecoveries()
        open()
    }

    /// Channel up (+1) or down (-1), wrapping around the ends of the list.
    func zap(_ step: Int) {
        guard !isStopped, let next = Channel.neighbour(of: channel.id, in: zapList, step: step), next.id != channel.id else {
            showInfo()
            return
        }
        tune(to: next, after: zapPacing.delay(at: .now))
    }

    /// Switches to `target` (a channel list pick); the current channel just closes the list.
    /// The banner changes at once; the server is asked for the stream after `delay`.
    func tune(to target: Channel, after delay: Duration = .zero) {
        showsGuide = false
        showsCategories = false
        showsControls = false
        openMenu = nil
        guard !isStopped, target.id != channel.id else {
            showInfo()
            return
        }
        previousChannel = channel
        stalls = StallRecoveries()
        channel = channels.first { $0.id == target.id } ?? target
        pausedAt = nil
        isBehindLive = false
        externalSelection = trackMemory.selection(for: channel.id)
        audioOptions = []
        subtitleOptions = []
        guide = nil
        open(after: delay)
        Task { await refreshGuide() }
    }

    func showInfo() {
        showsInfo = true
        scheduleHide()
    }

    /// «Предыдущий канал»: back to the channel watched before (and from there back again).
    func tunePrevious() {
        guard let previous = previousChannel else {
            showInfo()
            return
        }
        tune(to: channels.first { $0.id == previous.id } ?? previous)
    }

    /// Back with nothing open: the banner first (when it is up on a playing channel), then leave.
    /// true when Back was used up here.
    func handleBack() -> Bool {
        if showsInfo, state == .playing, !isPaused {
            hideTask?.cancel()
            showsInfo = false
            return true
        }
        return false
    }

    /// A typed channel number: that channel (an adult one only from the adult category, as
    /// everywhere). false when the list has none of that number.
    func tune(number: Int) -> Bool {
        guard !isStopped, let target = filter.channel(number: number, in: channels) else { return false }
        tune(to: target)
        return true
    }

    /// The number pad (the options row's «123»), for a remote without digits.
    func openNumberPad() {
        guard !isStopped else { return }
        showsControls = false
        openMenu = nil
        showsGuide = false
        showsNumberPad = true
    }

    func closeNumberPad() {
        showsNumberPad = false
        scheduleHide()
    }

    /// Opens the channel list at the channel on screen; the banner makes room for it. The
    /// channel keeps playing underneath.
    func showGuide() {
        guard !isStopped else { return }
        hideTask?.cancel()
        showsInfo = false
        showsControls = false
        openMenu = nil
        showsCategories = false
        showsGuide = true
        listOpenings += 1
    }

    /// Left in the channel list: the category column beside it.
    func showCategories() {
        guard showsGuide, filterOptions.count > 1 else { return }
        showsCategories = true
    }

    /// Right in the category column: back to the channels.
    func hideCategories() {
        showsCategories = false
    }

    /// A category picked in the column: the list (and channel up / down) is now that one.
    func selectCategory(_ next: ChannelFilter) {
        filter = next
        showsCategories = false
        listOpenings += 1
    }

    /// The column's entries: Favourites, All, the categories (an exclusive one last).
    var filterOptions: [ChannelFilterOption] {
        ChannelFilter.options(for: channels, server: categories.isEmpty ? nil : categories).filter { $0.count > 0 || $0.filter == filter }
    }

    /// Select on the picture: the banner with the options row, focus on it.
    func showControls() {
        guard !isStopped else { return }
        hideTask?.cancel()
        showsGuide = false
        showsInfo = true
        showsControls = true
    }

    /// Menu in the options row: an open list first, then the row itself.
    func closeControls() {
        if openMenu != nil {
            openMenu = nil
            return
        }
        showsControls = false
        scheduleHide()
    }

    // MARK: - Favourite

    var isFavorite: Bool {
        channels.first { $0.id == channel.id }?.favorite ?? channel.favorite
    }

    /// The star: shown at once, put back when the server says no. Zapping keeps going
    /// through the list the player was opened from (a channel just unstarred stays in place).
    func toggleFavorite() {
        guard let service else { return }
        let id = channel.id
        let favorite = !isFavorite
        setFavorite(favorite, id)
        Task { [weak self] in
            do {
                try await service.setFavorite(channelId: id, favorite)
            } catch {
                self?.setFavorite(!favorite, id)
                _ = self?.appState?.message(for: error)
            }
        }
    }

    private func setFavorite(_ favorite: Bool, _ id: Int) {
        if let index = channels.firstIndex(where: { $0.id == id }) { channels[index].favorite = favorite }
        if channel.id == id { channel.favorite = favorite }
    }

    // MARK: - Audio and subtitles

    /// The audio entries of the programme on air: its own list (labels from the API), else
    /// the stream's renditions.
    func audioEntries(at date: Date = Date()) -> [LiveTrack] {
        if channel.external {
            return ExternalTracks.entries(options: audioOptions.map { ($0.name, $0.language) }, renditions: renditions[front].audio)
        }
        if let audio = onAir(at: date).now?.audio, !audio.isEmpty {
            return audio.filter { entry in audioOptions.isEmpty || optionIndex(for: entry, in: audioOptions, renditions: renditions[front].audio) != nil }
        }
        return audioOptions.map { LiveTrack(name: $0.name, label: $0.name, lang: $0.language) }
    }

    func subtitleEntries(at date: Date = Date()) -> [LiveTrack] {
        if channel.external {
            return ExternalTracks.entries(options: subtitleOptions.map { ($0.menuName, $0.language) }, renditions: renditions[front].subtitles)
        }
        if let subtitles = onAir(at: date).now?.subtitles {
            return subtitles.filter { entry in
                subtitleOptions.isEmpty || optionIndex(for: entry, in: subtitleOptions, renditions: renditions[front].subtitles) != nil
            }
        }
        return subtitleOptions.map { LiveTrack(name: $0.name, label: $0.name, lang: $0.language) }
    }

    /// The voice that plays now (nil: none known).
    var audioTrack: LiveTrack? {
        activeSelection.audio(in: audioEntries(), prefs: prefs, defaultName: defaultRendition(\.audio))
    }

    /// The subtitles shown now (nil: off).
    var subtitleTrack: LiveTrack? {
        activeSelection.subtitle(in: subtitleEntries(), audio: audioTrack, prefs: prefs, defaultName: defaultRendition(\.subtitles))
    }

    /// The NAME of the own channel's rendition its master marks DEFAULT=YES: the server
    /// marks the one the profile's languages pick. An external stream's DEFAULT is its
    /// provider's, not the profile's: nil.
    private func defaultRendition(_ kind: KeyPath<LiveRenditions, [HLSRendition]>) -> String? {
        channel.external ? nil : renditions[front][keyPath: kind].first(where: \.isDefault)?.name
    }

    /// The viewer's audio pick: sticks by name across programmes and channels for this session.
    func selectAudio(_ entry: LiveTrack) {
        if channel.external {
            externalSelection.audio = .init(entry)
            trackMemory.save(externalSelection, for: channel.id)
        } else {
            selection.audio = .init(entry)
        }
        openMenu = nil
        applyTracks(force: true)
    }

    /// The viewer's subtitle pick (nil: off).
    func selectSubtitle(_ entry: LiveTrack?) {
        if channel.external {
            externalSelection.subtitle = .some(entry.map(LiveTrackSelection.Pick.init))
            trackMemory.save(externalSelection, for: channel.id)
        } else {
            selection.subtitle = .some(entry.map(LiveTrackSelection.Pick.init))
        }
        subtitleText = nil
        openMenu = nil
        applyTracks(force: true)
    }

    /// Chooses the renditions of the item on screen (and of one loading underneath) for
    /// the programme on air; again whenever the programme changes.
    private func applyTracks(force: Bool = false) {
        let program = onAir(at: Date()).now
        guard force || program?.key != tracksProgram else { return }
        tracksProgram = program?.key
        for slot in [front, back] {
            guard let item = players[slot].currentItem, item.status == .readyToPlay else { continue }
            select(in: item, slot: slot)
        }
    }

    private func select(in item: AVPlayerItem, slot: Int) {
        let master = renditions[slot]
        Task { [weak self] in
            guard let self else { return }
            let asset = item.asset
            var audioLine = "-", audioNames: [String] = []
            if let group = try? await asset.loadMediaSelectionGroup(for: .audible) {
                let options = await StreamOption.describe(group.options)
                if item === self.players[self.front].currentItem { self.audioOptions = options }
                // the choice once the options are known (a programme without its own list uses them)
                if let entry = self.audioTrack, let index = self.optionIndex(for: entry, in: options, renditions: master.audio),
                   group.options.indices.contains(index) {
                    item.select(group.options[index], in: group)
                }
                audioNames = options.map(\.name)
                if let playing = item.currentMediaSelection.selectedMediaOption(in: group), let index = group.options.firstIndex(of: playing) {
                    let name = LiveRenditions.name(ofOption: index, options: options.map { ($0.name, $0.language) }, renditions: master.audio)
                    audioLine = "\(name ?? "?") [option \(index) «\(playing.displayName)» \(options[index].language)]"
                }
            }
            var subtitleLine = "off"
            if let group = try? await asset.loadMediaSelectionGroup(for: .legible) {
                let all = await StreamOption.describe(group.options)
                if item === self.players[self.front].currentItem { self.subtitleOptions = all.filter { !$0.isForcedOnly } }
                if let entry = self.subtitleTrack, let index = self.optionIndex(for: entry, in: all, renditions: master.subtitles),
                   group.options.indices.contains(index) {
                    item.select(group.options[index], in: group)
                    subtitleLine = "\(entry.name) [option \(index)]"
                } else {
                    item.select(nil, in: group)
                }
            }
            Self.log.info("""
                live tracks: audio \(self.audioTrack?.name ?? "-", privacy: .public) → \(audioLine, privacy: .public) \
                of \(audioNames, privacy: .public) / master \(master.audio.map(\.name), privacy: .public); \
                subtitles \(subtitleLine, privacy: .public) / master \(master.subtitles.map(\.name), privacy: .public)
                """)
        }
    }

    /// The option of an entry (`LiveRenditions`): aligned with the master's rendition of
    /// that NAME (by title, else the master's order checked by language, else the order
    /// within the language), else an option titled so, else the first of its language.
    private func optionIndex(for entry: LiveTrack, in options: [StreamOption], renditions: [HLSRendition]) -> Int? {
        let usable = options.enumerated().filter { !$0.element.isForcedOnly }
        if channel.external {
            // the entries are the usable options in order: `o<i>` is the i-th of them
            guard let i = ExternalTracks.index(of: entry), usable.indices.contains(i) else { return nil }
            return usable[i].offset
        }
        let index = LiveRenditions.option(named: entry.name, lang: entry.lang,
                                          options: usable.map { ($0.element.name, $0.element.language) }, renditions: renditions)
        return index.map { usable[$0].offset }
    }

    // MARK: - Quality

    /// The «Качество» rows: our channels the film player's choices, an external one its
    /// stream's own sizes when it has several; none means no menu.
    var qualityEntries: [LiveQualityEntry] {
        let saver = dataSaverOn
        let saverNote = String(localized: "Data Saver: up to 480p", bundle: .localized)
        if channel.external {
            let variants = externalVariants[front]
            guard variants.offersChoice else { return [] }
            let cap = variants.size(forCap: externalCap)
            // «Экономия трафика»: «Auto» and the taller sizes are not offered (when the stream has a size to keep to)
            let capped = saver && variants.sizes.contains { $0.height <= DataSaver.maxHeight }
            return [LiveQualityEntry(id: "auto", title: VideoQuality.auto.displayName, isOn: cap == nil, pick: .cap(nil), isDisabled: capped)]
                + variants.sizes.map {
                    LiveQualityEntry(id: $0.label, title: $0.label, isOn: $0 == cap, pick: .cap($0.height),
                                     detail: capped && $0 == cap ? saverNote : nil, isDisabled: capped && $0.height > DataSaver.maxHeight)
                }
        }
        return VideoQuality.allCases.map { q in
            if saver {
                // our channels play at 480p: that row is the one on, with its note, the rest are not offered
                let on = q == DataSaver.quality
                return LiveQualityEntry(id: q.rawValue, title: q.displayName, isOn: on, pick: .quality(q),
                                        detail: on ? saverNote : nil, isDisabled: !on)
            }
            var title = q.displayName
            if q == .auto, quality == .auto, let applied = appliedQuality.flatMap(PlayerMenus.appliedName) {
                title += " (\(applied))"
            }
            return LiveQualityEntry(id: q.rawValue, title: title, isOn: q == quality, pick: .quality(q))
        }
    }

    func selectQuality(_ pick: LiveQualityEntry.Pick) {
        openMenu = nil
        switch pick {
        case .quality(let q):
            guard q != quality, !channel.external, !dataSaverOn else { return }
            quality = q
            preferences.quality = q
            appliedQuality = nil
            refreshAppliedQuality()
            // the stream again at the live edge, with the new `q`
            open()
        case .cap(let height):
            guard channel.external else { return }
            externalCaps[channel.id] = height
            for slot in 0..<2 { applyCap(slot) }
        }
    }

    /// «Экономия трафика» is on: our channels play at 480p, an external one is capped at 480 lines.
    private var dataSaverOn: Bool { preferences.dataSaver }

    /// The quality our channel's stream is asked for (`q`, and the quality-info read): the pick, or 480p
    /// whatever it says while the saver is on. The pick itself (`quality`) is kept.
    private var streamQuality: VideoQuality { DataSaver.effectiveLiveQuality(quality, on: dataSaverOn) }

    /// The height an external channel is capped at: this session's pick for it, never above the saver's 480
    /// (none is «Auto»).
    private var externalCap: Int? {
        let picked = externalCaps[channel.id]
        return dataSaverOn ? min(picked ?? DataSaver.maxHeight, DataSaver.maxHeight) : picked
    }

    private func refreshAppliedQuality() {
        let q = quality, sent = streamQuality
        Task { [weak self] in
            guard let info = try? await self?.service?.liveQuality(sent), let self, self.quality == q else { return }
            self.appliedQuality = info.applied
        }
    }

    /// Caps an external item at the picked size (none: no cap, the stream's own choice).
    private func applyCap(_ slot: Int) {
        guard channel.external, let item = players[slot].currentItem else { return }
        let size = externalVariants[slot].size(forCap: externalCap)
        item.preferredMaximumResolution = size.map { CGSize(width: $0.width, height: $0.height) } ?? .zero
    }

    func hideGuide() {
        showsGuide = false
        showsCategories = false
        if isPaused { showsInfo = true }
        scheduleHide()
    }

    /// Play/Pause (allowed on live, every platform). Playing again goes on from where it
    /// stopped while the stream still holds that moment — an own channel keeps about
    /// `ownLiveWindow` seconds, an external stream its seekable range; a longer pause comes
    /// back at the live edge.
    func togglePause() {
        guard state == .playing else { return }
        if player.timeControlStatus == .paused {
            let paused = pausedAt.map { Date().timeIntervalSince($0) } ?? 0
            pausedAt = nil
            if let range = liveRange {
                let window = channel.external ? range.upperBound - range.lowerBound
                    : min(Self.ownLiveWindow, range.upperBound - range.lowerBound)
                if paused > window || player.currentTime().seconds < range.lowerBound + 1 { seekToLiveEdge() }
            }
            player.play()
            scheduleHide()
        } else {
            pausedAt = Date()
            player.pause()
            hideTask?.cancel()
            // With the channel list up the banner waits for it to close (`hideGuide`).
            showsInfo = !showsGuide
        }
        updateLiveLag()
    }

    /// How much of the past an own channel's live playlist keeps.
    static let ownLiveWindow: TimeInterval = 60
    /// Further behind the live edge than this, «В эфир» shows instead of LIVE.
    static let behindLiveThreshold: TimeInterval = 10
    /// More than `behindLiveThreshold` behind the live edge (after a pause).
    private(set) var isBehindLive = false
    /// When the viewer paused; a stream opened meanwhile is not paused.
    @ObservationIgnored private(set) var pausedAt: Date?

    /// The seekable range of a live stream (nil for one with a duration: a VOD loop).
    private var liveRange: ClosedRange<Double>? {
        guard let item = player.currentItem, !item.duration.isNumeric,
              let r = item.seekableTimeRanges.last?.timeRangeValue, r.start.isNumeric, r.end.isNumeric, r.end > r.start
        else { return nil }
        return r.start.seconds...r.end.seconds
    }

    /// Seconds behind the live edge (nil: no edge known).
    var liveLag: Double? {
        liveRange.map { max(0, $0.upperBound - player.currentTime().seconds) }
    }

    /// «В эфир»: back to the live edge, playing.
    func goLive() {
        guard state == .playing else { return }
        pausedAt = nil
        seekToLiveEdge()
        player.play()
        isBehindLive = false
        scheduleHide()
    }

    func updateLiveLag() {
        let behind = state == .playing && (liveLag ?? 0) > Self.behindLiveThreshold
        if behind != isBehindLive { isBehindLive = behind }
    }

    /// The app went to the background: live cannot be caught up later, so stop the items.
    func suspend() {
        guard !isStopped else { return }
        startTask?.cancel()
        swapTask?.cancel()
        externalWatch?.cancel()
        audioCheck?.cancel()
        cancelStallWatch()
        teardown(0)
        teardown(1)
        isHoldingFrame = false
    }

    func resumeFromBackground() {
        guard !isStopped, players.allSatisfy({ $0.currentItem == nil }) else { return }
        open()
    }

    // MARK: - Stream

    private var back: Int { 1 - front }

    /// Starts the current channel in the player underneath. A picture on screen is held:
    /// paused on its last frame until the new one is ready, however many channels are passed
    /// over meanwhile. The stream is asked for after `delay`.
    private func open(after delay: Duration = .zero) {
        startTask?.cancel()
        swapTask?.cancel()
        teardown(back)
        tracksProgram = nil
        // The old channel's cue does not belong to the new one, nor does its pause.
        subtitleText = nil
        isPaused = false
        pausedAt = nil
        if isHoldingFrame || (state == .playing && player.currentItem != nil && layers[front].isReadyForDisplay) {
            holdFrame()
        } else {
            teardown(front)
        }
        state = .connecting(isStarting: false)
        showInfo()
        nowPlaying.update(channel: channel, program: onAir(at: Date()).now)
        externalWatch?.cancel()
        audioCheck?.cancel()
        cancelStallWatch()
        audioNote = nil
        playbackPath = channel.external ? nil : LivePlaybackPath(route: .antresol, format: "HLS")
        externalSources = []
        guard delay > .zero else {
            tuneIn()
            return
        }
        startTask = Task { [weak self] in
            guard (try? await Task.sleep(for: delay)) != nil else { return }
            self?.tuneIn()
        }
    }

    /// Asks for the current channel's stream.
    private func tuneIn() {
        if channel.external {
            openExternal()
            return
        }
        let id = channel.id
        startTask = Task { [weak self] in
            await self?.connect(channelId: id)
        }
    }

    /// The picture on screen stays on its last frame. Nothing its item still reports may
    /// pass for news of the channel being loaded, so it is no longer listened to.
    private func holdFrame() {
        player.pause()
        stopObserving(front)
        isHoldingFrame = true
    }

    // MARK: - External channel

    /// The sources this platform plays, from the primary; the channel becomes the last one.
    private func openExternal() {
        let id = channel.id
        // the sources that played badly here lately go last
        externalSources = sourceMemory.ordered(channel.stream?.playable(on: ChannelStream.tvOSTags) ?? [], channel: id)
        externalAttempt = 0
        silentAttempts = []
        acceptedSilent = nil
        if let service { Task { await service.setLastChannel(id) } }
        guard !externalSources.isEmpty else {
            failExternal(channel.stream == nil
                ? String(localized: "This channel won’t open right now", bundle: .localized)
                : String(localized: "This channel doesn’t play on Apple TV", bundle: .localized))
            return
        }
        tryExternal()
    }

    /// Loads source `externalAttempt` into the player underneath: the provider's URL as
    /// given with its headers, the server's redirect with the media key.
    private func tryExternal() {
        let id = channel.id, attempt = externalAttempt, source = externalSources[attempt], slot = back
        state = .connecting(isStarting: false)
        startTask?.cancel()
        startTask = Task { [weak self] in
            guard let self, let appState = self.appState, let client = appState.client else { return }
            var key: String?
            if source.isServerPath, let coordinator = self.coordinator {
                key = try? await coordinator.mediaKeyStore(for: client).key()
            }
            guard !Task.isCancelled, self.channel.id == id, !self.isStopped else { return }
            guard let url = client.urls.externalStream(source, mediaKey: key) else {
                self.externalFailed()
                return
            }
            // never the URL: a provider's may carry credentials
            Self.log.info("live: external source \(attempt + 1) of \(self.externalSources.count), headers \(source.headers.keys.sorted(), privacy: .public)")
            self.playbackPath = LivePlaybackPath.external(source, attempt: attempt, count: self.externalSources.count)
            self.renditions[slot] = LiveRenditions()
            self.externalVariants[slot] = StreamVariants()
            self.load(url, headers: source.headers, into: slot)
            self.watchExternalStart(id: id, attempt: attempt)
            // the master's renditions name the stream's options (best effort)
            if let master = await Self.fetchMaster(url, headers: source.headers),
               !Task.isCancelled, self.channel.id == id, self.externalAttempt == attempt, !self.isStopped {
                self.renditions[slot] = LiveRenditions(master: master)
                self.externalVariants[slot] = StreamVariants(master: master)
                let codecs = StreamCodecs(master: master)
                if var path = self.playbackPath {
                    path.format = path.format ?? "HLS"
                    path.video = path.video ?? codecs.video
                    path.audio = path.audio ?? codecs.audio
                    self.playbackPath = path
                }
                self.applyCap(slot)
                self.applyTracks(force: true)
            }
        }
    }

    private func watchExternalStart(id: Int, attempt: Int) {
        externalWatch?.cancel()
        externalWatch = Task { [weak self] in
            try? await Task.sleep(for: Self.externalStartTimeout)
            guard !Task.isCancelled, let self, self.channel.id == id, self.externalAttempt == attempt,
                  case .connecting = self.state else { return }
            Self.log.error("live: external source \(attempt + 1) did not start in time")
            self.externalFailed()
        }
    }

    /// The stream's master playlist with the source's headers, nil when it is not one.
    nonisolated static func fetchMaster(_ url: URL, headers: [String: String]) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.httpShouldHandleCookies = false
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              data.count < 2_000_000, data.starts(with: Data("#EXTM3U".utf8)) else { return nil }
        return data
    }

    /// The source failed (an error, no start in time, an end right away, a long stall): it
    /// is remembered as bad here, then the next fallback; with none left, a source that played
    /// without sound (with the note) rather than nothing; else the message, once.
    private func externalFailed() {
        guard !isStopped, channel.external else { return }
        externalWatch?.cancel()
        audioCheck?.cancel()
        cancelStallWatch()
        if externalSources.indices.contains(externalAttempt) {
            sourceMemory.markBad(externalSources[externalAttempt], channel: channel.id)
        }
        // the silent source kept as the last resort failed too: nothing more to try
        let step: ExternalFallback.Step = acceptedSilent != nil ? .giveUp
            : ExternalFallback.afterFailure(attempt: externalAttempt, count: externalSources.count, silent: silentAttempts)
        switch step {
        case .tryNext(let next):
            externalAttempt = next
            restartExternal(keepingPicture: false)
        case .acceptSilent(let silent):
            externalAttempt = silent
            acceptedSilent = silent
            restartExternal(keepingPicture: false)
        case .giveUp:
            failExternal(String(localized: "This channel won’t open right now", bundle: .localized))
        }
    }

    /// The source on screen plays without a sound this device decodes (MP2, DTS, no audio
    /// track): the next source while the picture holds, else this one with the note.
    private func externalSilent() {
        guard !isStopped, channel.external else { return }
        let attempt = externalAttempt
        Self.log.error("live: external source \(attempt + 1) has no playable audio")
        if acceptedSilent == attempt {
            showAudioNote()
            return
        }
        silentAttempts.insert(attempt)
        if externalSources.indices.contains(attempt) {
            sourceMemory.markBad(externalSources[attempt], channel: channel.id)
        }
        switch ExternalFallback.afterSilence(attempt: attempt, count: externalSources.count) {
        case .tryNext(let next):
            externalAttempt = next
            restartExternal(keepingPicture: true)
        case .acceptSilent(let silent):
            acceptedSilent = silent
            showAudioNote()
        case .giveUp:
            break
        }
    }

    private func showAudioNote() {
        audioNote = String(localized: "This channel has no supported audio", bundle: .localized)
        showInfo()
    }

    /// Loads source `externalAttempt`: the picture on screen held (paused, dimmed) until the
    /// new one is ready, or dropped.
    private func restartExternal(keepingPicture: Bool) {
        swapTask?.cancel()
        // A frame held since a zap stays, whatever the source that failed to start.
        if isHoldingFrame || (keepingPicture && state == .playing && player.currentItem != nil && layers[front].isReadyForDisplay) {
            teardown(back)
            holdFrame()
        } else {
            teardown(0)
            teardown(1)
            isHoldingFrame = false
        }
        tryExternal()
    }

    private func failExternal(_ message: String) {
        externalWatch?.cancel()
        startTask?.cancel()
        swapTask?.cancel()
        teardown(0)
        teardown(1)
        isHoldingFrame = false
        hideTask?.cancel()
        showsInfo = true
        showsGuide = false
        showsControls = false
        openMenu = nil
        state = .failed(message)
        nowPlaying.update(channel: channel, program: nil, isPlaying: false)
    }

    /// An item failed or stopped: an external channel tries its next source.
    private func itemFailed() {
        if channel.external { externalFailed() } else { fail(nil) }
    }

    /// An external stream played to its end (a provider's VOD loop, a dropped live):
    /// again from the start when it played a while, else it is a broken source.
    private func itemEnded() {
        guard channel.external, !isStopped else { return }
        if Date().timeIntervalSince(externalPlayingSince ?? .distantFuture) >= 10 {
            open()
        } else {
            externalFailed()
        }
    }

    private func connect(channelId: Int) async {
        guard let appState, let coordinator, let client = appState.client, let service else { return }
        do {
            let key = try await coordinator.mediaKeyStore(for: client).key()
            let stream = try await service.tuneInStream(channelId: channelId, mediaKey: key, quality: streamQuality) { [weak self] in
                await self?.channelIsStarting(channelId)
            }
            guard !Task.isCancelled, channel.id == channelId, !isStopped else { return }
            renditions[back] = stream.renditions
            externalVariants[back] = StreamVariants()
            if let applied = stream.appliedQuality, !applied.isEmpty { appliedQuality = applied }
            load(stream.url, into: back)
        } catch {
            guard !Task.isCancelled, channel.id == channelId, !isStopped else { return }
            fail(error)
        }
    }

    /// The server answered "starting": say so under the spinner.
    private func channelIsStarting(_ channelId: Int) {
        guard channel.id == channelId, case .connecting = state else { return }
        state = .connecting(isStarting: true)
    }

    /// The AVURLAsset options for an external stream's headers: User-Agent by its public
    /// key, every header (Referer too) by "AVURLAssetHTTPHeaderFieldsKey" (honoured by
    /// AVFoundation on tvOS for the playlist, its variants and segments).
    nonisolated static func assetOptions(headers: [String: String]) -> [String: Any] {
        guard !headers.isEmpty else { return [:] }
        var options: [String: Any] = ["AVURLAssetHTTPHeaderFieldsKey": headers]
        if let ua = headers["User-Agent"] { options[AVURLAssetHTTPUserAgentKey] = ua }
        return options
    }

    private func load(_ url: URL, headers: [String: String] = [:], into slot: Int) {
        teardown(slot)
        let item = headers.isEmpty ? AVPlayerItem(url: url)
            : AVPlayerItem(asset: AVURLAsset(url: url, options: Self.assetOptions(headers: headers)))
        // Join at the live edge; there is nothing to catch up on.
        item.automaticallyPreservesTimeOffsetFromLive = true
        let itemID = ObjectIdentifier(item)
        let player = players[slot]
        // The renditions are chosen here, from the profile's defaults and the viewer's picks.
        player.appliesMediaSelectionCriteriaAutomatically = false
        // Subtitles come out as text for the view to draw (above the banner when it is up).
        let receiver = LiveLegibleReceiver { [weak self] text in
            guard let self, self.front == slot, self.isItem(itemID, in: slot) else { return }
            if self.subtitleText != text { self.subtitleText = text }
        }
        item.add(receiver.output)
        legibleReceivers[slot] = receiver
        player.replaceCurrentItem(with: item)
        keyValueObservers[slot] = [
            item.observe(\.status, options: [.new]) { [weak self] item, _ in
                let status = item.status
                Task { @MainActor in
                    guard let self, self.isItem(itemID, in: slot) else { return }
                    switch status {
                    case .readyToPlay:
                        self.itemIsReady(slot)
                        // Shown at once (its first frame was up): the swap chose the tracks.
                        if self.front != slot { self.select(in: item, slot: slot) }
                    case .failed: self.itemFailed()
                    default: break
                    }
                }
            },
            layers[slot].observe(\.isReadyForDisplay, options: [.new]) { [weak self] layer, _ in
                let ready = layer.isReadyForDisplay
                Task { @MainActor in
                    guard ready, let self, self.isItem(itemID, in: slot) else { return }
                    self.swapIfReady(slot)
                }
            },
            player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
                let status = player.timeControlStatus
                let paused = status == .paused
                Task { @MainActor in
                    guard let self, self.front == slot, self.isItem(itemID, in: slot) else { return }
                    self.watchStall(status)
                    guard !self.isHoldingFrame, self.isPaused != paused else { return }
                    self.isPaused = paused
                }
            },
        ]
        notificationObservers[slot] = [
            NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isItem(itemID, in: slot) else { return }
                    self.itemFailed()
                }
            },
            NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isItem(itemID, in: slot) else { return }
                    self.itemEnded()
                }
            },
        ]
        player.play()
    }

    private func isItem(_ id: ObjectIdentifier, in slot: Int) -> Bool {
        players[slot].currentItem.map(ObjectIdentifier.init) == id
    }

    /// The item can play: show it as soon as its first frame is up, or after a short grace
    /// period when the layer does not say so.
    private func itemIsReady(_ slot: Int) {
        swapIfReady(slot)
        guard slot != front || state != .playing else { return }
        swapTask?.cancel()
        swapTask = Task { [weak self] in
            try? await Task.sleep(for: Self.firstFrameGrace)
            guard !Task.isCancelled else { return }
            self?.swap(to: slot)
        }
    }

    private func swapIfReady(_ slot: Int) {
        guard players[slot].currentItem?.status == .readyToPlay, layers[slot].isReadyForDisplay else { return }
        swap(to: slot)
    }

    /// Puts `slot` on screen and lets the held picture go.
    private func swap(to slot: Int) {
        guard !isStopped, players[slot].currentItem != nil, state != .playing || slot != front else { return }
        swapTask?.cancel()
        let old = front
        front = slot
        if old != slot { teardown(old) }
        subtitleText = nil
        isHoldingFrame = false
        isPaused = players[slot].timeControlStatus == .paused
        state = .playing
        if channel.external {
            externalWatch?.cancel()
            externalPlayingSince = Date()
        }
        if let item = players[slot].currentItem { select(in: item, slot: slot) }
        inspectTracks(slot: slot)
        // It may have started (or stuck) before it was on screen, when its player was not listened to.
        watchStall(players[slot].timeControlStatus)
        nowPlaying.update(channel: channel, program: onAir(at: Date()).now, isPlaying: true)
        scheduleHide()
    }

    // MARK: - Sound and stalls

    /// The stream on screen a moment after its first frame: its codecs for the banner, and for
    /// an external channel whether it has a sound this device plays (none: the next source).
    private func inspectTracks(slot: Int) {
        audioCheck?.cancel()
        let id = channel.id, attempt = externalAttempt, external = channel.external
        audioCheck = Task { [weak self] in
            try? await Task.sleep(for: Self.audioCheckDelay)
            guard !Task.isCancelled, let self, self.channel.id == id, self.front == slot, self.state == .playing,
                  let item = self.players[slot].currentItem else { return }
            let info = await Self.trackInfo(item)
            guard !Task.isCancelled, self.channel.id == id, self.front == slot, self.isItem(ObjectIdentifier(item), in: slot) else { return }
            if var path = self.playbackPath {
                path.video = info.video ?? path.video
                path.audio = info.audio ?? path.audio
                self.playbackPath = path
            }
            Self.log.info("live: tracks video \(info.video ?? "?", privacy: .public) audio \(info.audio ?? "?", privacy: .public) silent \(info.silent)")
            guard external, self.externalAttempt == attempt else { return }
            if info.silent {
                self.externalSilent()
            } else if info.known, self.externalSources.indices.contains(attempt) {
                self.sourceMemory.markGood(self.externalSources[attempt], channel: id)
            }
        }
    }

    struct TrackInfo: Equatable {
        var video: String?
        var audio: String?
        /// The item has tracks to tell by.
        var known = false
        /// A picture but no enabled audio track this device decodes.
        var silent = false
    }

    /// The item's tracks: the first video and audio codec, and whether a sound plays.
    static func trackInfo(_ item: AVPlayerItem) async -> TrackInfo {
        var info = TrackInfo()
        var hasVideo = false, playableAudio = false
        for track in item.tracks {
            guard let asset = track.assetTrack else { continue }
            let descriptions = (try? await asset.load(.formatDescriptions)) ?? []
            let name = descriptions.first.flatMap { MediaCodecName.name(fourCC: Self.fourCC(CMFormatDescriptionGetMediaSubType($0))) }
            switch asset.mediaType {
            case .video:
                hasVideo = true
                info.video = info.video ?? name
            case .audio:
                info.audio = info.audio ?? name
                let playable = (try? await asset.load(.isPlayable)) ?? true
                if track.isEnabled, playable, name.map(MediaCodecName.isPlayableAudio) ?? true { playableAudio = true }
            default:
                break
            }
        }
        info.known = hasVideo
        info.silent = hasVideo && !playableAudio
        return info
    }

    nonisolated static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> UInt32($0)) & 0xff) }
        return String(bytes: bytes, encoding: .ascii) ?? ""
    }

    /// A started stream waiting for data: after `stallTimeout` it is stuck.
    private func watchStall(_ status: AVPlayer.TimeControlStatus) {
        let now = ProcessInfo.processInfo.systemUptime
        if status == .playing { stalls.playing(at: now) } else { stalls.interrupted(at: now) }
        guard status == .waitingToPlayAtSpecifiedRate else {
            cancelStallWatch()
            return
        }
        guard state == .playing, pausedAt == nil, stallWatch == nil else { return }
        let id = channel.id
        stallWatch = Task { [weak self] in
            try? await Task.sleep(for: Self.stallTimeout)
            guard !Task.isCancelled, let self, self.channel.id == id, self.state == .playing,
                  self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
            self.stallWatch = nil
            self.stalled()
        }
    }

    private func cancelStallWatch() {
        stallWatch?.cancel()
        stallWatch = nil
    }

    /// Stuck for `stallTimeout`: an external channel's next source; else the stream again at the
    /// live edge (`StallRecoveries`), and after that the error with Try Again.
    func stalled() {
        Self.log.error("live: stalled for \(Self.stallTimeout.components.seconds) s")
        if channel.external, acceptedSilent == nil, externalAttempt + 1 < externalSources.count {
            externalFailed()
        } else if stalls.reopen() {
            open()
        } else {
            itemFailed()
        }
    }

    private func seekToLiveEdge() {
        guard let range = player.currentItem?.seekableTimeRanges.last?.timeRangeValue else { return }
        player.seek(to: range.end, toleranceBefore: .positiveInfinity, toleranceAfter: .zero)
    }

    private func teardown(_ slot: Int) {
        if slot == front { subtitleText = nil }
        stopObserving(slot)
        players[slot].pause()
        players[slot].replaceCurrentItem(with: nil)
    }

    private func stopObserving(_ slot: Int) {
        legibleReceivers[slot] = nil
        keyValueObservers[slot].forEach { $0.invalidate() }
        keyValueObservers[slot] = []
        notificationObservers[slot].forEach(NotificationCenter.default.removeObserver)
        notificationObservers[slot] = []
    }

    /// Shows the server's message (busy, screen time, a gone channel), else "can't be shown".
    private func fail(_ error: Error?) {
        swapTask?.cancel()
        teardown(0)
        teardown(1)
        isHoldingFrame = false
        hideTask?.cancel()
        showsInfo = true
        showsGuide = false
        showsControls = false
        openMenu = nil
        var message = String(localized: "The channel can’t be shown", bundle: .localized)
        if let error {
            // nil: signed out (401).
            guard let text = appState?.message(for: error) else { return }
            message = text
        }
        state = .failed(message)
        nowPlaying.update(channel: channel, program: nil, isPlaying: false)
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: Self.infoDuration)
            guard !Task.isCancelled, let self, self.state == .playing, !self.isPaused, !self.showsControls else { return }
            self.showsInfo = false
        }
    }

    // MARK: - Guide

    /// The guide and the list again, every 30 s; what did not change is not assigned (the
    /// view reads every one of them, and the list is thousands of channels with an external
    /// source).
    private func refresh() async {
        await refreshGuide()
        guard let service, let list = try? await service.list() else { return }
        guard !isStopped, !list.channels.isEmpty else { return }
        if channels != list.channels { channels = list.channels }
        if let fresh = list.categories, fresh != categories { categories = fresh }
        if let fresh = channels.first(where: { $0.id == channel.id }), fresh != channel {
            channel = fresh
        }
        applyTracks()
        nowPlaying.update(channel: channel, program: onAir(at: Date()).now, isPlaying: state == .playing && !isPaused)
    }

    private func refreshGuide() async {
        let id = channel.id
        guard let service, let fresh = try? await service.guide(channelId: id) else { return }
        guard !isStopped, channel.id == id, fresh != guide else { return }
        guide = fresh
        applyTracks()
    }

    /// Called every few seconds by the view: a programme boundary picks the new
    /// programme's default tracks (unless the viewer picked one).
    func tick() {
        applyTracks()
        updateLiveLag()
    }
}

/// Which list the options row opened.
enum TrackMenuKind: Equatable {
    case audio
    case subtitles
    case quality
}

/// A row of the live «Качество» list.
struct LiveQualityEntry: Identifiable, Equatable {
    enum Pick: Equatable {
        /// Our channel: the server's `q`.
        case quality(VideoQuality)
        /// An external channel: the height to cap at, nil for «Авто».
        case cap(Int?)
    }

    let id: String
    let title: String
    let isOn: Bool
    let pick: Pick
    /// A note on the row's trailing side («Data Saver: up to 480p»).
    var detail: String?
    /// Not offered («Экономия трафика» plays at 480p).
    var isDisabled = false
}
