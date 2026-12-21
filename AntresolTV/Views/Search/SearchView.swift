import AntresolKit
import SwiftUI

/// The Search tab: the native tvOS search field and keyboard, Browse tiles while nothing
/// is typed, and results grouped by kind (movies, shows, music) as they arrive.
struct SearchView: View {
    /// Switches the shell to a library tab (Browse tiles).
    let onBrowse: (ShellTab) -> Void

    @Environment(AppState.self) private var appState
    @Environment(AddonWays.self) private var addons
    @State private var query = ""
    @State private var model = SearchModel()

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            content
                .padding(.bottom, 100)
        }
        .reportsTabScroll()
        .scrollClipDisabled()
        .ignoresSafeArea(edges: .horizontal)
        .background(Theme.Colors.background.ignoresSafeArea())
        .searchable(text: $query, prompt: Text("Movies, shows and music"))
        .task(id: query) { await model.search(query, using: appState, addons: addons) }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .idle:
            browse
        case .searching:
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 300)
        case .failed(let message):
            ErrorStateView(message: message) {
                Task { await model.search(query, using: appState, addons: addons) }
            }
            .frame(minHeight: 500)
        case .results(let groups):
            if groups.isEmpty, model.addonSections.isEmpty, model.asks.isEmpty, model.addonsSearching || model.asksSearching {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 300)
            } else if groups.isEmpty, model.addonSections.isEmpty, model.asks.isEmpty {
                VStack(spacing: 20) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 64))
                        .foregroundStyle(Theme.Colors.label3)
                    Text(verbatim: String(localized: "No results for “\(query)”", bundle: .localized))
                        .font(Theme.Typography.headline)
                        .foregroundStyle(Theme.Colors.label)
                    Text("Try another title or artist.")
                        .font(Theme.Typography.body)
                        .foregroundStyle(Theme.Colors.label2)
                }
                .frame(maxWidth: .infinity, minHeight: 360)
            } else {
                results(groups)
            }
        }
    }

    private func results(_ groups: [SearchGroup]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Layout.shelfSpacing - 16) {
            ForEach(groups) { group in
                ShelfRow(title: group.title, items: group.entries, id: \.id) { entry in
                    NavigationLink(value: Route.item(entry.destination)) {
                        PosterCard(card: entry.card)
                    }
                    .buttonStyle(CardButtonStyle())
                    // A song's card leads to its album, and Play starts that album at the song.
                    .playsOnPlayPause(entry.destination, song: entry.card.id == entry.destination.id ? nil : entry.card.id)
                }
            }
            // The addons' own results, under their own headings, after the library's.
            ForEach(model.addonSections) { section in
                ShelfRow(title: section.label, items: section.titles, id: \.id) { title in
                    NavigationLink(value: Self.route(for: title)) {
                        PosterCard(card: Self.card(for: title))
                    }
                    .buttonStyle(CardButtonStyle())
                    .modifier(PlaysLibraryTitle(card: title.libraryId == nil ? nil : Self.card(for: title)))
                }
            }
            // A kid's titles the library lacks, to ask a parent for, last.
            if !model.asks.isEmpty {
                ShelfRow(title: String(localized: "Ask", bundle: .localized), items: model.asks, id: \.id) { candidate in
                    NavigationLink(value: Self.route(for: candidate)) {
                        RequestCandidateCard(candidate: candidate)
                    }
                    .buttonStyle(CardButtonStyle())
                }
            }
        }
        .padding(.top, 20)
    }

    /// A movie or show opens the page of a title off the library (it has «Ask a Parent»); an album its own.
    private static func route(for candidate: KidCandidate) -> Route {
        candidate.isVideo ? .title(TitleRef(candidate)) : .request(candidate)
    }

    /// A title the library has opens its page; one it lacks opens the page of a title off the library.
    private static func route(for title: AddonTitle) -> Route {
        title.libraryId == nil ? .title(TitleRef(title)) : .item(card(for: title))
    }

    private static func card(for title: AddonTitle) -> Card {
        Card(id: title.libraryId ?? 0, kind: ItemKind(rawValue: title.kind), title: title.title, year: title.year, poster: title.poster)
    }

    /// Play/Pause on an addon's result the library has; one it lacks has nothing to play here.
    private struct PlaysLibraryTitle: ViewModifier {
        let card: Card?

        func body(content: Content) -> some View {
            if let card {
                content.playsOnPlayPause(card)
            } else {
                content
            }
        }
    }

    // MARK: Browse

    private var browse: some View {
        VStack(alignment: .leading, spacing: 28) {
            Text("Browse")
                .font(Theme.Typography.sectionTitle)
                .foregroundStyle(Theme.Colors.label)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 32) {
                ForEach(BrowseTile.all) { tile in
                    Button {
                        onBrowse(tile.tab)
                    } label: {
                        BrowseTileView(tile: tile)
                    }
                    .buttonStyle(CardButtonStyle())
                }
            }
            .focusSection()
            Text("Search for movies, shows and music in your library.")
                .font(Theme.Typography.body)
                .foregroundStyle(Theme.Colors.label2)
                .padding(.top, 24)
        }
        .padding(.horizontal, Theme.Layout.margin)
        .padding(.top, 20)
    }
}

/// A colourful category tile on the Search tab.
private struct BrowseTile: Identifiable {
    let id: String
    let title: LocalizedStringKey
    let systemImage: String
    let colors: (UInt32, UInt32)
    let tab: ShellTab

    static let all: [BrowseTile] = [
        BrowseTile(id: "movies", title: "Movies", systemImage: "film", colors: (0xFF375F, 0xFF9F0A), tab: .movies),
        BrowseTile(id: "shows", title: "Shows", systemImage: "tv", colors: (0x5E5CE6, 0xBF5AF2), tab: .shows),
        BrowseTile(id: "music", title: "Music", systemImage: "music.note", colors: (0xBF5AF2, 0xFF375F), tab: .music),
    ]
}

private struct BrowseTileView: View {
    let tile: BrowseTile
    @Environment(\.isCardFocused) private var isFocused

    var body: some View {
        // Symbol top left in a fixed box and title pinned bottom left, so every tile's
        // title sits on the same line whatever the symbol's height.
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: tile.systemImage)
                .font(Theme.Typography.glyphXLarge)
                .foregroundStyle(Theme.Colors.label)
                .frame(height: 36, alignment: .leading)
            Spacer(minLength: 8)
            Text(tile.title)
                .font(Theme.Typography.headline)
                .foregroundStyle(Theme.Colors.label)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .padding(24)
        .frame(width: 262, height: 160, alignment: .topLeading)
        .background(
            LinearGradient(
                colors: [Color(hex: tile.colors.0), Color(hex: tile.colors.1)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        )
        .cardLift(isFocused: isFocused)
    }
}
