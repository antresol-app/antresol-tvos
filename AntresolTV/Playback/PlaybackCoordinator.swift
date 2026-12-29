import AntresolKit
import Foundation
import Observation
import SwiftUI

/// The single entry point for starting video playback. Views call `play(_:from:)`; the
/// shell presents the player for the pending request and reports when it closes, so
/// pages can refresh their progress.
@MainActor
@Observable
final class PlaybackCoordinator {
    /// Where playback starts.
    enum StartPoint: Hashable {
        /// The saved position, or the beginning when there is none or it was finished.
        case resume
        case beginning
        /// Offer "Resume from …" or "Start Over" when there is a saved position.
        /// (Every start that is not `.beginning` also offers other profiles' places, when there are any.)
        case ask
        /// From this position (file seconds), with no prompt: a place sent to this TV («Продолжить на TV»).
        case at(Double)

        /// A position fixed by the request: no saved position is asked for and no prompt is shown.
        var fixedPosition: Double? {
            if case .at(let seconds) = self { return max(seconds, 0) }
            return nil
        }
    }

    /// What to play: a movie, an episode, or a series (its next episode).
    struct Request: Identifiable, Hashable {
        let id = UUID()
        let card: Card
        let start: StartPoint
        /// The version (file) to play; nil plays the item's first file.
        var fileId: Int?
        /// Which other profiles' places the resume prompt may offer: `.none` once the viewer has chosen where to
        /// start («Continue from Their Place»); `.series` when the app picked the episode (the series' Play /
        /// Continue); else only those in this very film or episode.
        var familyOffer = FamilyOffer.sameItem
        /// A Family member's prompt may offer its own mark («Моя отметка · С1 Э2 0:43»): not when the page that
        /// started it offers it itself.
        var asksOwnMark = true
    }

    /// A live channel to watch: the whole list, and the filter it was opened from (channel
    /// up / down stays inside it).
    struct LiveRequest: Identifiable, Hashable {
        let id = UUID()
        let channel: Channel
        let channels: [Channel]
        let filter: ChannelFilter
        /// The server's category list, to name `filter` in the player.
        var categories: [ChannelCategory] = []
    }

    /// A trailer the server plays itself (`Trailer.play`), over the title it belongs to.
    struct TrailerRequest: Identifiable, Hashable {
        let id = UUID()
        let trailer: Trailer
        let card: Card
    }

    /// A stream an addon's way started (`x/app/run`): played through the core's input player, or
    /// directly. `run` is what asked for it, to ask again for a fresh link.
    struct WayRequest: Identifiable, Hashable {
        enum Source: Hashable {
            /// `/api/play/input/{id}`.
            case input(String)
            /// The addon's own stream, with its session and progress.
            case stream(WayPlay)
        }

        let id = UUID()
        let launch: WayLaunch
        let source: Source
        let run: WayRunRequest
        /// The viewer picked this voice, and what there was to choose from (`WayProgressUpdate`).
        var byHand = false
        var voices: [String] = []
        /// A slow start: the stream offered while there is no picture yet.
        var instead: OfferInstead?

        // by the screen it is, not by what it offers
        static func == (a: WayRequest, b: WayRequest) -> Bool { a.id == b.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    /// The request the player is showing, if any.
    var presented: Request?

    /// The addon stream the way player is showing, if any.
    var presentedWay: WayRequest?

    /// The trailer the trailer player is showing, if any.
    var presentedTrailer: TrailerRequest?

    /// The live channel the live player is showing, if any.
    var presentedChannel: LiveRequest?

    /// A full-screen player (video, trailer or live) covers the tabs. They stay alive
    /// under it, so their timers check this before doing work nobody sees. It holds until the
    /// cover is gone, not only until its request is cleared: a cover being dismissed still covers them.
    var isPresenting: Bool {
        presented != nil || presentedTrailer != nil || presentedChannel != nil || presentedWay != nil || !coversOnScreen.isEmpty
    }

    /// The requests whose full-screen cover is on screen (`coverAppeared` to `coverDisappeared`).
    private var coversOnScreen: Set<UUID> = [] {
        didSet { Self.videoHasScreen = !coversOnScreen.isEmpty }
    }

    /// A video player's cover is on screen (the music keeps quiet under it).
    private(set) static var videoHasScreen = false

    /// The cover of the request with `id` came on screen (the player's `onAppear`).
    func coverAppeared(_ id: UUID) {
        coversOnScreen.insert(id)
    }

    /// The cover of the request with `id` is gone (the player's `onDisappear`).
    func coverDisappeared(_ id: UUID) {
        coversOnScreen.remove(id)
    }

    /// Incremented each time the player closes; pages observe it to reload progress.
    private(set) var completedSessions = 0

    private var mediaKeys: MediaKeyStore?
    private var mediaKeyToken: String?

    func play(_ card: Card, from start: StartPoint = .resume, fileId: Int? = nil, familyOffer: FamilyOffer = .sameItem, asksOwnMark: Bool = true) {
        presented = Request(card: card, start: start, fileId: fileId, familyOffer: familyOffer, asksOwnMark: asksOwnMark)
    }

    /// Opens the live player on `channel`; channel up / down moves through the channels of
    /// `filter`, in the list's order.
    func watch(_ channel: Channel, channels: [Channel], filter: ChannelFilter = .all, categories: [ChannelCategory] = []) {
        presentedChannel = LiveRequest(channel: channel, channels: channels, filter: filter, categories: categories)
    }

    /// Opens the player of a stream an addon's way started.
    func playWay(
        _ launch: WayLaunch, source: WayRequest.Source, run: WayRunRequest, byHand: Bool = false, voices: [String] = [],
        instead: OfferInstead? = nil
    ) {
        presentedWay = WayRequest(launch: launch, source: source, run: run, byHand: byHand, voices: voices, instead: instead)
    }

    /// Closes every player, so another can start («Продолжить на TV»'s «Watch» over a playing one).
    /// Returns once the covers are gone (`isPresenting` is false), as a new cover cannot come up while an old one is going;
    /// a cover that has not gone after `coverDismissalTimeout` is given up on.
    func closePlayers() async {
        guard isPresenting else { return }
        presented = nil
        presentedWay = nil
        presentedTrailer = nil
        presentedChannel = nil
        if await !waitUntil(timeout: Self.coverDismissalTimeout, { !isPresenting }) {
            // One that never reported going must not keep the tabs idle for good.
            coversOnScreen.removeAll()
        }
    }

    /// The longest `closePlayers` waits for a cover to go (a slow box takes a second or two).
    static let coverDismissalTimeout: Duration = .seconds(5)

    /// The way player of `request` closed. Only that player's own presentation is cleared: a newer
    /// one stays up. Its progress was written (to the library item, for an input that names one),
    /// so pages reload as after any other player.
    func wayPlayerDidClose(_ request: WayRequest) {
        if presentedWay?.id == request.id { presentedWay = nil }
        completedSessions += 1
    }

    /// Opens the trailer player. A trailer is not a playback session: no progress, no
    /// Continue Watching, no Up Next, so `completedSessions` stays as it is.
    func playTrailer(_ trailer: Trailer, of card: Card) {
        presentedTrailer = TrailerRequest(trailer: trailer, card: card)
    }

    /// The live player closed. `completedSessions` is left alone: a channel is not a
    /// playback session, nothing of the library changed (TV is TV).
    /// Only `request`'s own player clears the presentation: a newer one stays up.
    func liveChannelDidClose(_ request: LiveRequest) {
        if presentedChannel?.id == request.id { presentedChannel = nil }
        liveSessions += 1
    }

    /// Incremented each time the live player closes, so the TV tab can refresh its list
    /// (favourites and the last channel may have changed there).
    private(set) var liveSessions = 0

    /// The player of `request` closed. It may report late (its last progress write is
    /// awaited first), so a request started meanwhile is left presented.
    func playerDidClose(_ request: Request) {
        if presented?.id == request.id { presented = nil }
        completedSessions += 1
    }

    /// The media-key cache for the signed-in profile; a new profile gets a new cache.
    func mediaKeyStore(for client: APIClient) -> MediaKeyStore {
        if let mediaKeys, mediaKeyToken == client.token {
            return mediaKeys
        }
        let store = MediaKeyStore(client: client)
        mediaKeys = store
        mediaKeyToken = client.token
        return store
    }
}

/// Whether a sheet is on screen, for what must wait until it is gone: a player presented while a sheet is still closing
/// goes down with it. Its content says `appeared()`, the sheet's `onDismiss` says `dismissed()`.
@MainActor
final class SheetWatch {
    private var isUp = false

    func appeared() { isUp = true }
    func dismissed() { isUp = false }

    /// Returns once the sheet is gone; one that never reports going is given up on after `timeout`.
    func gone(timeout: Duration = .seconds(10)) async {
        _ = await waitUntil(timeout: timeout) { !isUp }
    }
}

extension View {
    /// Tells the coordinator while this full-screen player's cover is on screen, so `closePlayers` can wait for it to go.
    func tracksCover(_ id: UUID, in playback: PlaybackCoordinator) -> some View {
        onAppear { playback.coverAppeared(id) }
            .onDisappear { playback.coverDisappeared(id) }
    }

    /// The remote's Play/Pause on a focused movie, show or episode card starts it (with
    /// resume), as in the TV app; on an album card it plays the album. Other cards
    /// keep the shell's handler (music).
    func playsOnPlayPause(_ card: Card, familyOffer: FamilyOffer = .sameItem) -> some View {
        modifier(PlayOnPlayPause(card: card, familyOffer: familyOffer))
    }
}

private struct PlayOnPlayPause: ViewModifier {
    let card: Card
    let familyOffer: FamilyOffer
    @Environment(AppState.self) private var appState
    @Environment(AudioPlayer.self) private var audio
    @Environment(PlaybackCoordinator.self) private var playback
    @Environment(AddonWays.self) private var addons
    @Environment(\.openRoute) private var openRoute

    func body(content: Content) -> some View {
        if card.isOnline {
            // A title off the library plays through its addon, as Select does on Home.
            content.onPlayPauseCommand {
                addons.playOnline(card, appState: appState, playback: playback) { openRoute(card.route) }
            }
        } else if card.kind.isVideo {
            content.onPlayPauseCommand { playback.play(card, from: .resume, familyOffer: familyOffer) }
        } else if card.kind == .album {
            content.onPlayPauseCommand { playAlbum() }
        } else {
            content
        }
    }

    private func playAlbum() {
        guard let client = appState.client else { return }
        Task {
            do {
                let tracks = try await client.album(id: card.id).tracks
                guard !tracks.isEmpty else { return }
                audio.play(tracks: tracks, startAt: 0)
            } catch {
                if let message = appState.message(for: error) { appState.showNotice(message) }
            }
        }
    }
}
