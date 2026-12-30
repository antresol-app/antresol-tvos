import AVKit
import AntresolKit
import SwiftUI

/// Full-screen player of a stream an addon's way started, presented by the shell for
/// `PlaybackCoordinator.presentedWay`. It opens at once over the title's artwork while the server gets
/// the stream ready (the core's input player can take a while), then plays it in the system player with
/// the stream's subtitles. Menu closes it.
struct WayPlayerView: View {
    let request: PlaybackCoordinator.WayRequest

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppState.self) private var appState
    @Environment(AddonWays.self) private var addons
    @Environment(PlaybackCoordinator.self) private var coordinator
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: WayPlayerModel
    /// Up was pressed while an offer («Продолжить на TV») waits: its buttons are up.
    @State private var offerArmed = false

    init(request: PlaybackCoordinator.WayRequest) {
        self.request = request
        _model = State(initialValue: WayPlayerModel(request: request))
    }

    var body: some View {
        ZStack {
            Theme.Colors.letterbox.ignoresSafeArea()
            // The system player comes with the first picture: until then the stream offered instead stays in reach.
            // One branch, so the button and its focus live through both.
            if model.state == .preparing || (model.state == .playing && model.instead != nil) {
                waiting
            } else if case .failed(let message) = model.state {
                PlaybackErrorView(card: request.launch.card, message: message, instead: model.instead, takeInstead: take) {
                    Task { await model.retry() }
                } close: {
                    dismiss()
                }
            } else {
                WayPlayerController(
                    model: model, subtitle: model.subtitleText, subtitleRaised: model.isPaused, tracks: model.subtitles,
                    selected: model.subtitleIndex, quality: model.qualityChoice, canStartOver: model.canStartOver,
                    canChooseSource: model.canChooseSource,
                    offerWaiting: appState.offer != nil && !offerArmed, onOfferUp: { offerArmed = true }
                )
                    .ignoresSafeArea()
                    .overlay {
                        if model.isSwitching {
                            ProgressView()
                                .padding(36)
                                .glassSurface(in: Circle(), highlighted: false, interactive: false)
                        }
                    }
                    .overlay(alignment: .top) {
                        if let notice = model.notice {
                            NoticeBanner(message: notice, systemImage: "exclamationmark.circle")
                                .padding(.top, 60)
                                .transition(Theme.Motion.slide(from: .top, reduceMotion: reduceMotion))
                        }
                    }
                    .animation(Theme.Motion.easeOut, value: model.notice)
                    .offerBanner(overPlayer: true, armed: offerArmed) { offerArmed = false }
            }
        }
        // «Audio & source…»: the way's own choice over the stream (the shell's sheet is under this cover).
        .sheet(item: $model.chooser, onDismiss: { model.chooserDismissed() }) { launch in
            WaySheetView(launch: launch, player: model)
                .environment(appState)
                .environment(addons)
                .environment(coordinator)
        }
        .task { await model.start(appState: appState, coordinator: coordinator) }
        .onChange(of: appState.offer?.id) { offerArmed = false }
        .onChange(of: model.didFinish) { _, finished in
            if finished { dismiss() }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: Task { await model.suspend() }
            case .active: Task { await model.resumeFromBackground() }
            default: model.flushProgress()
            }
        }
        .onDisappear {
            Task {
                await model.stop()
                coordinator.wayPlayerDidClose(request)
            }
        }
    }
}

extension WayPlayerView {
    /// The artwork and the spinner while the stream gets ready, with «Play online» under them for a slow start. The
    /// focus rests in the middle, on nothing to press, until the viewer moves it or the button asks for it.
    fileprivate var waiting: some View {
        ZStack {
            PreparingView(card: request.launch.card)
            if let instead = model.instead {
                VStack(spacing: 0) {
                    Spacer()
                    Color.clear
                        .frame(width: 400, height: 120)
                        .focusable()
                    Spacer()
                    InsteadButton(instead: instead) { take(instead) }
                        .padding(.bottom, 100)
                }
            }
        }
    }

    /// Closes this player, which drops the waiting start, then plays the stream.
    fileprivate func take(_ instead: OfferInstead) {
        Task {
            await coordinator.closePlayers()
            instead.start()
        }
    }
}

/// `AVPlayerViewController` with the system transport bar and info panel, the stream's subtitles over
/// the video and, in the bar, «Start Over» for a stream resumed in the middle that the player cannot rewind
/// past its start, and what the addon's answer gives: a Subtitles menu when it lists any, a Quality
/// menu when it offers several (and the ref to play another), and «Audio & source…» (the way's own choice).
/// The stream's own audio and subtitle renditions (`AVMediaSelection`) are the system panel's: it lists
/// them by itself, so the answer needs to list none.
private struct WayPlayerController: UIViewControllerRepresentable {
    let model: WayPlayerModel
    let subtitle: String?
    let subtitleRaised: Bool
    let tracks: [SubtitleTrack]
    let selected: Int?
    let quality: StreamQuality?
    let canStartOver: Bool
    let canChooseSource: Bool
    /// An offer waits with its buttons down: Up brings them (`onOfferUp`).
    let offerWaiting: Bool
    let onOfferUp: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = model.player
        let overlay = SubtitleOverlayView()
        if let container = controller.contentOverlayView {
            overlay.frame = container.bounds
            overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(overlay)
        }
        context.coordinator.subtitleView = overlay
        context.coordinator.systemInfoActions = controller.infoViewActions
        context.coordinator.offerUp.install(on: controller.view)
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== model.player {
            controller.player = model.player
        }
        context.coordinator.offerUp.onUp = onOfferUp
        context.coordinator.offerUp.isEnabled = offerWaiting
        context.coordinator.subtitleView?.text = subtitle
        context.coordinator.subtitleView?.raised = subtitleRaised
        let menu = Coordinator.MenuState(
            tracks: tracks, selected: selected, quality: quality, canStartOver: canStartOver, canChooseSource: canChooseSource,
            dialogue: model.dialogue
        )
        if context.coordinator.menu != menu {
            context.coordinator.menu = menu
            controller.transportBarCustomMenuItems = menuItems()
            // The info panel's own «From Beginning» goes to where the player's item starts: for a stream resumed in
            // the middle that is not the film's beginning, so «Start Over» stands there too. The system's one is put
            // back by hand: assigning nil leaves the panel with no action.
            controller.infoViewActions = canStartOver ? [startOverAction()] : context.coordinator.systemInfoActions
        }
    }

    /// Only what has something to choose: no empty menu, and none missing when there is a choice.
    private func menuItems() -> [UIMenuElement] {
        var items: [UIMenuElement] = []
        if canStartOver { items.append(startOverAction()) }
        // an input's stream: the tracks are the system panel's, the switch is ours
        if let dialogue = model.dialogue {
            let toggle = PlayerMenus.dialogueSwitch(dialogue) { [weak model] on in model?.selectDialogue(on) }
            items.append(UIMenu(
                title: String(localized: "Audio", bundle: .localized), image: UIImage(systemName: "speaker.wave.2"), children: [toggle]
            ))
        }
        if !tracks.isEmpty { items.append(subtitleMenu()) }
        if let quality { items.append(qualityMenu(quality)) }
        if canChooseSource {
            items.append(UIAction(
                title: String(localized: "Audio & source…", bundle: .localized), image: UIImage(systemName: "list.bullet")
            ) { [weak model] _ in
                MainActor.assumeIsolated { model?.chooseSource() }
            })
        }
        return items
    }

    private func startOverAction() -> UIAction {
        UIAction(title: String(localized: "Start Over", bundle: .localized), image: UIImage(systemName: "arrow.counterclockwise")) { [weak model] _ in
            MainActor.assumeIsolated { model?.startOver() }
        }
    }

    /// The qualities the addon offers, by its own names, the playing one ticked; another restarts the
    /// stream at the position it is at.
    private func qualityMenu(_ quality: StreamQuality) -> UIMenu {
        let actions = quality.options.map { name in
            UIAction(title: name, state: name == quality.current ? .on : .off) { [weak model] _ in
                MainActor.assumeIsolated { model?.selectQuality(name) }
            }
        }
        return UIMenu(
            title: String(localized: "Quality", bundle: .localized),
            image: UIImage(systemName: "slider.horizontal.3"),
            options: .singleSelection,
            children: actions
        )
    }

    private func subtitleMenu() -> UIMenu {
        var actions = [
            UIAction(title: String(localized: "Off", bundle: .localized), state: selected == nil ? .on : .off) { [weak model] _ in
                MainActor.assumeIsolated { model?.selectSubtitle(nil) }
            },
        ]
        for track in tracks {
            actions.append(UIAction(title: TrackLabels.describe(track), state: track.index == selected ? .on : .off) { [weak model] _ in
                MainActor.assumeIsolated { model?.selectSubtitle(track.index) }
            })
        }
        return UIMenu(
            title: String(localized: "Subtitles", bundle: .localized),
            image: UIImage(systemName: "captions.bubble"),
            options: .singleSelection,
            children: actions
        )
    }

    final class Coordinator {
        struct MenuState: Equatable {
            var tracks: [SubtitleTrack]
            var selected: Int?
            var quality: StreamQuality?
            var canStartOver: Bool
            var canChooseSource: Bool
            var dialogue: PlayDialogue?
        }

        var subtitleView: SubtitleOverlayView?
        var menu: MenuState?
        var systemInfoActions: [UIAction] = []
        let offerUp = OfferUpTrigger()
    }
}
