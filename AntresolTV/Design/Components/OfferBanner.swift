import AntresolKit
import SwiftUI

/// «Продолжить на TV» across the top of the screen: «Continue Arrival from 0:43? · from Anna» on a glass card with
/// «Watch» and «Not now». It never takes the focus by itself. Over a playing video it holds no button until Up is
/// pressed (`showsButtons`; then «Watch» takes the focus, `takesFocus`) and says «▲ Watch», so the video plays on
/// and keeps the remote. In the shell of the tvOS 17 top bar (where the corner is the bar's and the profile pill's:
/// `OfferCard` has no room there) its buttons are there for the focus engine, and the whole banner is a focus
/// section. Menu on its buttons is «Not now». While «Watch» waits for its answer it stays as it is and keeps the
/// focus (a spinner in place of its icon), and «Not now» does nothing then. The shell's offer on tvOS 18 and later is `OfferCard`.
struct OfferBanner: View {
    let offer: Offer
    /// «Watch» is waiting for the server.
    var isBusy = false
    var showsButtons = true
    /// The buttons came by the viewer's own Up: «Watch» takes the focus.
    var takesFocus = false
    let watch: () -> Void
    let notNow: () -> Void
    /// The focus left the buttons (over a video: back to its hint).
    var onLeave: (() -> Void)?

    @FocusState private var focused: OfferChoice?

    var body: some View {
        HStack(spacing: 28) {
            AvatarView(name: offer.from.name, preset: AvatarPreset(value: offer.from.avatar), photo: offer.from.photo, size: 52)
            VStack(alignment: .leading, spacing: 6) {
                Text("Continue \(offer.title) from \(PlaybackTime.clock(offer.startSec))?")
                    .font(Theme.Typography.headline)
                    .foregroundStyle(Theme.Colors.label)
                    .lineLimit(2)
                    .accessibilityIdentifier("offer.title")
                Text("from \(offer.from.name)")
                    .font(Theme.Typography.meta)
                    .foregroundStyle(Theme.Colors.label2)
                    .lineLimit(1)
            }
            .fixedSize(horizontal: false, vertical: true)
            if showsButtons {
                OfferButtons(isBusy: isBusy, focused: $focused, watch: watch, notNow: notNow, spacing: 20)
                    // the buttons keep their words; the question wraps instead
                    .fixedSize()
            } else {
                Text("▲ Watch")
                    .font(Theme.Typography.meta)
                    .foregroundStyle(Theme.Colors.label2)
                    .fixedSize()
                    .accessibilityIdentifier("offer.hint")
            }
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 20)
        .glassSurface(in: RoundedRectangle(cornerRadius: Theme.Radius.sheet, style: .continuous), highlighted: false, interactive: false)
        // The whole banner is the target: Up from anything under its width (the hero's buttons sit left of
        // «Watch») lands on the buttons.
        .focusSection()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("offer.banner")
        .onExitCommand(perform: focused == nil ? nil : notNow)
        .onChange(of: takesFocus, initial: true) { _, takes in
            if takes, showsButtons { focused = .watch }
        }
        .onChange(of: focused) { old, new in
            if old != nil, new == nil { onLeave?() }
        }
    }
}

/// The two answers to an offer.
enum OfferChoice: Hashable {
    case watch, notNow
}

/// «Watch» and «Not now»: the offer's two buttons, as a banner and a card both draw them. `focused` is the
/// owner's focus state, which holds the button that has the focus.
private struct OfferButtons: View {
    var isBusy = false
    var focused: FocusState<OfferChoice?>.Binding
    let watch: () -> Void
    let notNow: () -> Void
    var spacing: CGFloat = 20

    var body: some View {
        GlassGroup(spacing: spacing) {
            HStack(spacing: spacing) {
                Button(action: watch) {
                    Label {
                        Text("Watch")
                    } icon: {
                        if isBusy {
                            ProgressView().scaleEffect(0.6)
                        } else {
                            Image(systemName: "play.fill")
                        }
                    }
                }
                .buttonStyle(PillButtonStyle(kind: .primary))
                .focused(focused, equals: .watch)
                .accessibilityIdentifier("offer.watch")
                Button("Not now", action: notNow)
                    .buttonStyle(PillButtonStyle(kind: .glass))
                    .focused(focused, equals: .notNow)
                    .accessibilityIdentifier("offer.notNow")
            }
        }
    }
}

/// «Продолжить на TV» in the shell: a small glass card in the top-right corner, «“Arrival” at 0:43» over
/// «from Anna · ▲ Watch», above the page's top row and over none of it. It has no buttons and takes no focus by
/// itself. The card is a focus stop of its own while it is closed: Up from the page reaches it (the overlay
/// around it is a focus section as wide as the screen), and it opens downward over the page's right end with
/// «Watch» (which takes the focus at once) and «Not now». The focus leaving the card closes it; the page does not
/// move. Down on the open card closes it under the focus, which goes to the page as it does when «Not now» closes it.
/// Menu on its buttons is «Not now». Nothing plays without «Watch». While «Watch» waits for its answer it keeps the
/// focus (a spinner in place of its icon), and «Not now» does nothing then.
struct OfferCard: View {
    let offer: Offer
    /// «Watch» is waiting for the server.
    var isBusy = false
    let watch: () -> Void
    let notNow: () -> Void

    /// The card's width: «Watch» and «Not now» side by side fit it.
    static let width: CGFloat = 550

    @FocusState private var cardFocused: Bool
    @FocusState private var choice: OfferChoice?
    /// Down was pressed on the open card: it is closed (and takes no focus) for a moment.
    @State private var dismissed = false

    /// The buttons are there while the focus is on the card or on one of them.
    private var isOpen: Bool {
        (cardFocused || choice != nil) && !dismissed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 16) {
                AvatarView(name: offer.from.name, preset: AvatarPreset(value: offer.from.avatar), photo: offer.from.photo, size: 48)
                VStack(alignment: .leading, spacing: 2) {
                    // a long title is cut at its end; the place it goes on from stays
                    HStack(spacing: 8) {
                        Text("“\(offer.title)”")
                            .lineLimit(1)
                        Text("at \(PlaybackTime.clock(offer.startSec))")
                            .fixedSize()
                    }
                    .font(Theme.Typography.headline)
                    .foregroundStyle(Theme.Colors.label)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("offer.title")
                    HStack(spacing: 8) {
                        Text("from \(offer.from.name)")
                            .lineLimit(1)
                        if !isOpen {
                            Text(verbatim: "·")
                            Text("▲ Watch")
                                .fixedSize()
                                .accessibilityIdentifier("offer.hint")
                        }
                    }
                    .font(Theme.Typography.meta)
                    .foregroundStyle(Theme.Colors.label2)
                }
            }
            if isOpen {
                OfferButtons(isBusy: isBusy, focused: $choice, watch: watch, notNow: notNow, spacing: 16)
                    .fixedSize()
                    // centred in the card: the pills' lift on focus keeps clear of its edges
                    .frame(maxWidth: .infinity)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 10)
        .padding(.bottom, isOpen ? 16 : 10)
        .frame(width: Self.width, alignment: .topLeading)
        .glassSurface(in: RoundedRectangle(cornerRadius: Theme.Radius.sheet, style: .continuous), highlighted: false, interactive: false)
        // Closed, the card itself is what the focus engine finds; it hands the focus on to «Watch» at once.
        .focusable(!isOpen && !dismissed)
        .focusEffectDisabled()
        .focused($cardFocused)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Continue \(offer.title) from \(PlaybackTime.clock(offer.startSec))?"))
        .accessibilityIdentifier("offer.banner")
        .onExitCommand(perform: isOpen ? notNow : nil)
        .onChange(of: cardFocused) { _, focused in
            if focused { choice = .watch }
        }
        .onMoveCommand { direction in
            // a move handler takes the whole move from the focus engine, so the sideways ones are made here
            switch direction {
            case .down: dismiss()
            case .left: if choice == .notNow { choice = .watch }
            case .right: if choice == .watch { choice = .notNow }
            default: break
            }
        }
        .animation(Theme.Motion.easeOut, value: isOpen)
    }

    /// Down: the card closes under the focus, so the focus system finds a new place for it, on the page (the card
    /// takes no focus meanwhile, or the closed card would be the nearest). That is where it goes when «Not now» closes
    /// the card, and where the focus engine's own Down finds nothing to move to (Home without a hero has nothing at the
    /// card's width).
    private func dismiss() {
        guard isOpen else { return }
        dismissed = true
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            dismissed = false
        }
    }
}
