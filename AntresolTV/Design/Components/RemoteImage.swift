import AntresolKit
import SwiftUI
import UIKit

/// Server artwork loaded through `ImagePipeline` with the signed-in profile's Bearer header.
/// It fills the frame it is given (aspect fill, clipped); nothing is drawn until the image
/// arrives, so callers put their placeholder behind it.
struct RemoteImage: View {
    /// A server image field (`poster`, `backdrop`, `cover`...). `""` draws nothing.
    let path: String
    /// Paths tried in order when `path` does not load (an episode's frame may be gone with
    /// the media disk, then the series' backdrop shows).
    var fallbacks: [String] = []
    /// Longest side to decode, in pixels of a 2x screen (Apple TV 4K). Keep it near the
    /// on-screen size; a 1x screen (Apple TV HD) decodes half of it (`pixelSize`).
    var maxPixelSize: CGFloat = 600
    /// The fewest pixels to decode at any scale: for a picture drawn across more points
    /// than `maxPixelSize / 2` (a full-screen backdrop passes `ArtworkPixels.screenWidth`
    /// for both), the points it covers, so a 1x screen still gets its every pixel.
    var minPixelSize: CGFloat = 0
    /// Fit inside the frame (a logo) instead of filling it (artwork).
    var fit = false
    /// The picture on screen stays until the one for a new `path` is ready, instead of the
    /// placeholder showing between them.
    var keepsPrevious = false
    /// Where a fitted picture (and `placeholder`) sits in the frame; the middle unless given.
    var alignment: Alignment = .center
    /// The most a fitted picture takes of the frame (the frame may be wider than a logo gets).
    var fitLimit: CGSize?
    /// Drawn while no picture shows (until one arrives, and when none loads), then crossfaded away.
    var placeholder: AnyView?
    /// Called with the decoded image, e.g. to derive a tint colour.
    var onLoad: ((UIImage) -> Void)?
    /// Called when none of the paths loaded (not when the view went away first).
    var onFail: (() -> Void)?

    @Environment(AppState.self) private var appState
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    /// `maxPixelSize` for this screen's scale, `minPixelSize` at least.
    private var pixelSize: CGFloat {
        ArtworkPixels.longestSide(maxAt2x: maxPixelSize, atLeast: minPixelSize, scale: displayScale)
    }

    var body: some View {
        Color.clear
            .overlay(alignment: alignment) {
                if let image = image ?? cachedImage {
                    picture(image)
                        .transition(.opacity)
                } else if let placeholder {
                    placeholder
                        .transition(.opacity)
                }
            }
            .clipped()
            .task(id: candidates) { await load() }
    }

    @ViewBuilder
    private func picture(_ image: UIImage) -> some View {
        let view = Image(uiImage: image)
            .resizable()
            .aspectRatio(contentMode: fit ? .fit : .fill)
        if let fitLimit {
            // a flexible frame is as large as it is offered, up to the limit: the picture sits in it where `alignment` says
            view.frame(maxWidth: fitLimit.width, maxHeight: fitLimit.height, alignment: alignment)
        } else {
            view
        }
    }

    /// `path`, then the fallbacks, without empty or repeated ones.
    private var candidates: [String] {
        var seen = Set<String>()
        return ([path] + fallbacks).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// The server's copy at the step for the longest side to decode (a logo has only the
    /// whole image: the smaller copies are JPEGs).
    private var urls: [URL] {
        guard let client = appState.client else { return [] }
        let width = fit ? nil : Int(pixelSize.rounded(.up))
        return candidates.compactMap { client.urls.image($0, width: width) }
    }

    private var cachedImage: UIImage? {
        urls.lazy.compactMap { ImagePipeline.shared.cachedImage(for: $0, maxPixelSize: pixelSize) }.first
    }

    /// How long a fallback shows before the better path is tried once more (a busy server
    /// answers frames with 503 and `Retry-After: 5`).
    private static let retryDelay: Duration = .seconds(6)

    private func load() async {
        let urls = urls
        image = keepsPrevious ? cachedImage ?? image : nil
        guard let client = appState.client else { return }
        // Any failure (404, 503, offline, undecodable) moves on to the next path. Nothing
        // remembers a failure: the next time the view loads, the best path is asked again.
        guard let shown = await firstImage(in: urls, client: client) else {
            if !Task.isCancelled {
                image = nil
                onFail?()
            }
            return
        }
        guard shown > 0 else { return }
        // A fallback is showing: try the better paths once more after the server's pause.
        try? await Task.sleep(for: Self.retryDelay)
        guard !Task.isCancelled else { return }
        _ = await firstImage(in: Array(urls.prefix(shown)), client: client)
    }

    /// Loads the first path of `urls` that answers with an image and shows it; its index, or
    /// nil when none did (or the view went away).
    private func firstImage(in urls: [URL], client: APIClient) async -> Int? {
        for (index, url) in urls.enumerated() {
            let loaded = await ImagePipeline.shared.image(
                for: url, headers: client.authorizationHeaders(for: url), maxPixelSize: pixelSize
            )
            guard !Task.isCancelled else { return nil }
            if let loaded {
                withAnimation(Theme.Motion.easeOut) { image = loaded }
                onLoad?(loaded)
                return index
            }
        }
        return nil
    }
}
