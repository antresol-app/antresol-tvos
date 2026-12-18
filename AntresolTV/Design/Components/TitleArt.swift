import AntresolKit
import SwiftUI

/// A title's name the way the TV app sets it: its logo when the server sent one (`Card.logo`, in the
/// viewer's interface language or with no text of its own), else the name as words. The logo fits
/// (aspect fit, bottom left, transparent background) the box of `Theme.TitleLogo`, with the name as the
/// picture's label.
///
/// While the logo loads, its box is held and the words stand in it, then give way with a crossfade: the
/// page does not move when the logo arrives. A logo that does not load leaves the words and lets the box
/// go (no empty space where the picture was to be).
struct TitleArt: View {
    let title: String
    /// A server image path, or `""`: the words alone.
    let logo: String
    let box: Theme.TitleLogo.Box

    var body: some View {
        if logo.isEmpty {
            TitleWords(title: title, width: box.textWidth)
        } else {
            // a new logo is a new load: the failure of the last one is forgotten
            LogoTitle(title: title, logo: logo, box: box)
                .id(logo)
        }
    }
}

/// The name as words, as every page set it before logos.
private struct TitleWords: View {
    let title: String
    let width: CGFloat
    /// The shadow under the words; off while they stand in for a logo (the box casts its own).
    var shadow = true

    var body: some View {
        let words = Text(verbatim: title)
            .font(Theme.Typography.heroTitle)
            .foregroundStyle(Theme.Colors.label)
            .lineLimit(2)
            .minimumScaleFactor(0.6)
        if shadow {
            words
                .softShadow(Theme.Shadow.title)
                .frame(maxWidth: width, alignment: .leading)
        } else {
            words
                .frame(maxWidth: width, alignment: .leading)
        }
    }
}

private struct LogoTitle: View {
    let title: String
    let logo: String
    let box: Theme.TitleLogo.Box

    /// None of the paths loaded.
    @State private var failed = false
    /// The logo is on screen (the words stand in its place until it is).
    @State private var shown = false

    var body: some View {
        if failed {
            TitleWords(title: title, width: box.textWidth)
        } else {
            RemoteImage(
                path: logo,
                // a logo is as wide as it is tall or wider: its longest side is its width
                maxPixelSize: box.width * 2,
                fit: true,
                alignment: .bottomLeading,
                fitLimit: CGSize(width: box.width, height: box.height),
                placeholder: AnyView(TitleWords(title: title, width: box.textWidth, shadow: false)),
                onLoad: { _ in shown = true },
                onFail: { withAnimation(Theme.Motion.easeOut) { failed = true } }
            )
            .frame(maxWidth: box.textWidth, minHeight: box.height, maxHeight: box.height)
            .softShadow(Theme.Shadow.title)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(shown ? "title.logo" : "title.logo.loading")
        }
    }
}
