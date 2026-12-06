import AntresolKit
import SwiftUI

/// «Продолжить на TV»: «Continue Arrival from 0:43? · from Anna» on a glass card, with «Watch» and
/// «Not now». It never takes the focus by itself: over a playing video it holds no button until Up is
/// pressed (`showsButtons`; then «Watch» takes the focus, `takesFocus`) and says «▲ Watch»; elsewhere
/// the buttons are there for the focus engine to reach (Up from the top of the page). Menu on its
/// buttons is «Not now». While «Watch» waits for its answer it stays as it is and keeps the focus (a
/// spinner in place of its icon), and «Not now» does nothing then.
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

    private enum Choice: Hashable {
        case watch, notNow
    }

    @FocusState private var focused: Choice?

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
                GlassGroup(spacing: 20) {
                    HStack(spacing: 20) {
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
                        .focused($focused, equals: .watch)
                        .accessibilityIdentifier("offer.watch")
                        Button("Not now", action: notNow)
                            .buttonStyle(PillButtonStyle(kind: .glass))
                            .focused($focused, equals: .notNow)
                            .accessibilityIdentifier("offer.notNow")
                    }
                }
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
