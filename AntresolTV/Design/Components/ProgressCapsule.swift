import SwiftUI

/// A thin track with a filled share: how much of a title is watched, how far a programme is, where a
/// song is. Light on the dark page and over artwork; `onLight` on a focused white plate. The scrub bar
/// of the music player shows its handle with `showsHandle`.
struct ProgressCapsule: View {
    /// 0...1.
    let value: Double
    var onLight = false
    var height: CGFloat = 6
    var showsHandle = false

    private var share: Double { min(max(value, 0), 1) }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(onLight ? Theme.Colors.labelInverse3 : Theme.Colors.mediaFill)
                Capsule()
                    .fill(onLight ? Theme.Colors.labelInverse : Theme.Colors.label)
                    .frame(width: proxy.size.width * share)
                if showsHandle {
                    Circle()
                        .fill(onLight ? Theme.Colors.labelInverse : Theme.Colors.label)
                        .frame(width: Self.handle, height: Self.handle)
                        .shadow(color: .black.opacity(0.4), radius: 6)
                        .offset(x: proxy.size.width * share - Self.handle / 2)
                }
            }
            .frame(height: proxy.size.height)
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityValue(Text(verbatim: "\(Int((share * 100).rounded()))%"))
    }

    private static let handle: CGFloat = 26
}
