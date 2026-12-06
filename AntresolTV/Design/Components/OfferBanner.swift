import AntresolKit
import SwiftUI

/// «Продолжить на TV»: «Continue Arrival from 0:43? · from Anna» on a glass card, with «Watch» and
/// «Not now». Over a playing video it holds no button until Up is pressed (`showsButtons`): the video
/// keeps the focus and the card says «▲ Watch»; elsewhere the buttons are there at once.
struct OfferBanner: View {
    let offer: Offer
    /// «Watch» is waiting for the server.
    var isBusy = false
    var showsButtons = true
    let watch: () -> Void
    let notNow: () -> Void
    /// Menu while a button has the focus (over a video: back to the video, the banner stays).
    var onExit: (() -> Void)?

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
                            Label("Watch", systemImage: "play.fill")
                        }
                        .buttonStyle(PillButtonStyle(kind: .primary))
                        .focused($focused, equals: .watch)
                        .disabled(isBusy)
                        .accessibilityIdentifier("offer.watch")
                        Button("Not now", action: notNow)
                            .buttonStyle(PillButtonStyle(kind: .glass))
                            .focused($focused, equals: .notNow)
                            .accessibilityIdentifier("offer.notNow")
                    }
                }
                // the buttons keep their words; the question wraps instead
                .fixedSize()
                .focusSection()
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
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("offer.banner")
        .onExitCommand(perform: onExit)
        .onChange(of: showsButtons, initial: true) { _, shows in
            if shows { focused = .watch }
        }
    }
}
