import AntresolKit
import SwiftUI

/// The Home tab: hero, Continue Watching and every shelf from `/api/home`.
struct HomeView: View {
    @Environment(AppState.self) private var appState
    @Environment(PlaybackCoordinator.self) private var playback
    @Environment(AddonWays.self) private var addons
    @Environment(\.openRoute) private var openRoute
    /// Some card or header under the hero has the focus.
    @FocusState private var rowsHaveFocus: Bool
    @State private var model = HomeModel()

    var body: some View {
        Group {
            switch model.state {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                ErrorStateView(message: message) {
                    Task { await model.load(using: appState) }
                }
            case .loaded(let content):
                if content.isEmpty {
                    EmptyStateView(
                        systemImage: "sparkles.tv",
                        title: "Your library is empty",
                        message: "Add movies, shows or music to the server's media folders and they will appear here."
                    )
                } else {
                    shelves(content)
                }
            }
        }
        .background(Theme.Colors.background.ignoresSafeArea())
        .task { await model.load(using: appState) }
        // tvOS has no pull-to-refresh: Home coming up again (a reset tab) looks at the addons again.
        .task { await addons.load(using: appState, refresh: true) }
        .onChange(of: playback.completedSessions) {
            Task { await model.load(using: appState) }
        }
        .onChange(of: appState.libraryRevision) {
            // Want to Watch follows watchlist changes made from the hero or a page.
            Task { await model.load(using: appState) }
        }
    }

    private func shelves(_ content: HomeContent) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            // A plain stack: Home has a handful of shelves, and a lazy outer stack laid rows
            // created during a scroll out at zero height until they took focus.
            VStack(alignment: .leading, spacing: Theme.Layout.shelfSpacing) {
                if !content.features.isEmpty {
                    HeroView(features: content.features, rowsHaveFocus: rowsHaveFocus)
                        // The next row rises into the hero's bottom edge, as in the TV app.
                        .padding(.bottom, -Theme.Layout.heroOverlap)
                } else {
                    Color.clear.frame(height: 140)
                }

                // The rows as one, so the hero knows when the focus is in them.
                VStack(alignment: .leading, spacing: Theme.Layout.shelfSpacing) {
                    if let shelf = content.continueWatching {
                        // Like the TV app's Up Next row: select resumes (asking first), long
                        // press offers the details page or a fresh start.
                        ShelfRow(title: shelf.title, items: shelf.cards, id: \.uniqueKey) { card in
                            Button {
                                // A title watched outside the library: its addon plays it on from its own record.
                                if card.isOnline {
                                    addons.playOnline(card, appState: appState, playback: playback) { openRoute(card.route) }
                                } else {
                                    playback.play(card, from: .ask, familyOffer: .series)
                                }
                            } label: {
                                WideCard(card: card)
                            }
                            .buttonStyle(CardButtonStyle())
                            .playsOnPlayPause(card, familyOffer: .series)
                            .contextMenu {
                                Button {
                                    openRoute(card.route)
                                } label: {
                                    Label("Details", systemImage: "info.circle")
                                }
                                if !card.isOnline {
                                    Button {
                                        playback.play(card, from: .beginning)
                                    } label: {
                                        Label("Play from Beginning", systemImage: "arrow.counterclockwise")
                                    }
                                }
                            }
                        }
                    }

                    ForEach(content.shelves) { shelf in
                        let artworkHeight = shelf.cards.mixedShapeArtworkHeight
                        ShelfRow(
                            title: shelf.title,
                            items: shelf.cards,
                            id: \.uniqueKey,
                            destination: .shelf(id: shelf.id, title: shelf.title)
                        ) { card in
                            NavigationLink(value: card.route) {
                                PosterCard(card: card, artworkHeight: artworkHeight)
                            }
                            .buttonStyle(CardButtonStyle())
                            .playsOnPlayPause(card)
                        }
                    }
                }
                .focused($rowsHaveFocus)
            }
            .padding(.bottom, 100)
        }
        .reportsTabScroll()
        .ignoresSafeArea(edges: [.top, .horizontal])
    }
}
