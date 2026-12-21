import AntresolKit
import SwiftUI
import UIKit

/// «Продолжить на TV» at the top of a view: the shell's small card (`OfferCard`, in the top-right corner) or a
/// banner (`OfferBanner`) over a playing video and in the tvOS 17 shell. It never takes the focus by itself. In
/// the shell the card is a focus stop of its own, found by the focus engine: it sits in a strip across the screen's
/// top that is a focus section, so Up from the page's top row (from any column) reaches it, and it opens with «Watch»
/// and «Not now» (the strip ends above the page, as an overlap with the page's top row would stop Up from reaching
/// the card). The tvOS 17 top bar has the corner (the bar and the profile pill are there) and no room under it,
/// so that shell keeps the full-width banner below the bar (`topBar`). Over a video the banner holds no button
/// until Up (`armed`: then «Watch» takes the focus), so the video plays on and keeps the remote.
/// Menu on the buttons is «Not now». «Watch» and «Not now» go to `AppState.offers`; nothing plays without «Watch».
struct OfferOverlay: ViewModifier {
    /// Over a playing video: the buttons come with Up.
    var overPlayer = false
    /// Up was pressed over the video: the buttons are there and «Watch» has the focus.
    var armed = false
    /// The focus left the armed banner: it is a hint again.
    var disarm: (() -> Void)?
    /// The shell is the tvOS 17 top tab bar: a banner under it, not the corner's card.
    var topBar = false

    @Environment(AppState.self) private var appState
    @Environment(PlaybackCoordinator.self) private var playback
    @Environment(AddonWays.self) private var addons
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The shell's strip: from the screen's top to just above the page's top row (the Movies and Shows sort pills
    /// start at 124 pt), the card 24 pt down in it.
    private static let stripHeight: CGFloat = 122
    private static let cardTop: CGFloat = 24

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                // The shell's offer waits under a player (that player shows its own, or none).
                if let offer = appState.offer, overPlayer || !playback.isPresenting {
                    if overPlayer || topBar {
                        banner(offer)
                    } else {
                        card(offer)
                    }
                }
            }
            .animation(Theme.Motion.easeOut, value: appState.offer?.id)
    }

    private func banner(_ offer: Offer) -> some View {
        OfferBanner(
            offer: offer, isBusy: appState.isAnsweringOffer, showsButtons: !overPlayer || armed,
            takesFocus: overPlayer && armed, watch: watch, notNow: notNow,
            onLeave: overPlayer && armed ? disarm : nil
        )
        .padding(.horizontal, Theme.Layout.margin)
        .padding(.top, 50)
        .transition(Theme.Motion.slide(from: .top, reduceMotion: reduceMotion))
    }

    /// The card at the page's right margin, in a strip as wide as the screen: a focus section, so a focus moving
    /// up from any column finds the card. The card opens downward past the strip.
    private func card(_ offer: Offer) -> some View {
        OfferCard(offer: offer, isBusy: appState.isAnsweringOffer, watch: watch, notNow: notNow)
            .padding(.top, Self.cardTop)
            .padding(.horizontal, Theme.Layout.margin)
            .frame(maxWidth: .infinity, alignment: .topTrailing)
            .frame(height: Self.stripHeight, alignment: .top)
            .focusSection()
            .ignoresSafeArea()
            .transition(Theme.Motion.slide(from: .top, reduceMotion: reduceMotion))
    }

    private func watch() {
        let player = AppOfferPlayer(appState: appState, playback: playback, addons: addons)
        Task { await appState.offers.watch(player: player) }
    }

    private func notNow() {
        Task { await appState.offers.notNow() }
    }
}

extension View {
    /// The offer banner over this view (see `OfferOverlay`).
    func offerBanner(overPlayer: Bool = false, armed: Bool = false, disarm: (() -> Void)? = nil, topBar: Bool = false) -> some View {
        modifier(OfferOverlay(overPlayer: overPlayer, armed: armed, disarm: disarm, topBar: topBar))
    }
}

/// What «Watch» starts, with the app's players: a library title from the sent position (no prompt), or the
/// addon's stream by `x/app/run` with the offer's way, play-ref and start. A player that is up closes first.
@MainActor
struct AppOfferPlayer: OfferPlayer {
    let appState: AppState
    let playback: PlaybackCoordinator
    let addons: AddonWays

    func playItem(id: Int, startSec: Double, offer: Offer) async {
        // The item's own card (movie or episode) comes with it in the player; this one only shows meanwhile.
        let card = Card(id: id, kind: .movie, title: offer.title, subtitle: offer.subtitle, poster: offer.poster)
        await playback.closePlayers()
        playback.play(card, from: .at(startSec), familyOffer: .none)
    }

    func runOnline(addon: String, request: WayRunRequest, offer: Offer) async {
        guard let client = appState.client, let online = offer.online else { return }
        var request = request
        request.maxHeight = PlayerDevice.maxHeight
        let result: WayRunResult
        do {
            result = try await client.wayRun(addon: addon, request)
        } catch {
            addons.report(error, appState: appState)
            return
        }
        // The way as the addons list it, or as the offer names it (a way this profile's list does not show).
        let way = addons.snapshot.ways.first { $0.addonId == addon && $0.way.id == request.way }
            ?? AddonWay(addonId: addon, way: AppWay(id: request.way, label: offer.title, kinds: [request.kind], episodes: true))
        let card = Card(id: 0, kind: ItemKind(rawValue: request.kind), title: offer.title, subtitle: offer.subtitle,
                        poster: offer.poster, onServer: false)
        await playback.closePlayers()
        addons.finish(result, request: request, launch: WayLaunch(way: way, target: online.target, card: card),
                      appState: appState, playback: playback)
    }
}

/// Up on the remote (a press of the clickpad's top, or a swipe up) over `AVPlayerViewController` while an
/// offer waits: the banner's buttons come up. Off while no offer waits, so the player has every press.
final class OfferUpTrigger: NSObject, UIGestureRecognizerDelegate {
    var onUp: () -> Void = {}
    var isEnabled = false {
        didSet { recognizers.forEach { $0.isEnabled = isEnabled } }
    }

    private var recognizers: [UIGestureRecognizer] = []

    func install(on view: UIView) {
        let press = UITapGestureRecognizer(target: self, action: #selector(up))
        press.allowedPressTypes = [NSNumber(value: UIPress.PressType.upArrow.rawValue)]
        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(up))
        swipe.direction = .up
        for recognizer in [press, swipe] {
            recognizer.isEnabled = isEnabled
            // Beside the player's own: AVKit takes Up for its transport bar and would hold the press alone.
            recognizer.delegate = self
            recognizer.cancelsTouchesInView = false
            view.addGestureRecognizer(recognizer)
        }
        recognizers = [press, swipe]
    }

    @objc private func up() {
        onUp()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}
