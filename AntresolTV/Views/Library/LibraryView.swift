import AntresolKit
import SwiftUI

/// The Movies and Shows tabs: a large page title, the sort pill (Recently Added /
/// By Title / By Year) and a poster grid that loads further pages as focus nears the end. Where an addon has a
/// catalogue of the kind, a switch beside the title shows it in the same grid, with its genre and sort.
struct LibraryView: View {
    let kind: ItemKind
    let title: LocalizedStringKey

    @Environment(AppState.self) private var appState
    @Environment(PlaybackCoordinator.self) private var playback
    @Environment(AddonWays.self) private var addons
    @Environment(\.openRoute) private var openRoute
    @AppStorage private var storedSort: String
    /// `/api/items` of this section, sixty at a time (ten full rows of the grid).
    @State private var list = PagedList<Card>(key: \.uniqueKey)
    /// The picked catalogue's grid, and what narrows it.
    @State private var catalog = CatalogList()
    @State private var filters: (of: String, value: CatalogFilters)?
    @State private var genre: String?
    @State private var sortChoice: String?
    /// The entry being opened.
    @State private var opening: String?
    @State private var onScreen = false

    init(kind: ItemKind, title: LocalizedStringKey) {
        self.kind = kind
        self.title = title
        let key = "library.sort.\(kind.rawValue)"
        _storedSort = AppStorage(wrappedValue: ItemSort.recent.rawValue, key)
    }

    /// Loads the first page. A new sort order starts over; otherwise (the tab appearing
    /// again, a finished video) the first page is merged into the loaded cards, so later
    /// pages and the focused card stay.
    private func reload() async {
        let kind = kind
        let sort = sort.wrappedValue
        await list.reload(using: appState, key: sort) { client, offset, limit in
            try await client.items(kind: kind, sort: sort, limit: limit, offset: offset)
        }
    }

    private var sort: Binding<ItemSort> {
        Binding(
            get: { ItemSort(rawValue: storedSort) ?? .recent },
            set: { storedSort = $0.rawValue }
        )
    }

    /// Six posters spread over the content width, so the grid's right edge lines up with
    /// the sort pill's and both page margins are equal.
    private static let columnCount = 6
    private let columns = Array(
        repeating: GridItem(
            .fixed(Theme.Layout.gridPosterWidth),
            spacing: (Theme.Layout.contentWidth - Theme.Layout.gridPosterWidth * CGFloat(columnCount)) / CGFloat(columnCount - 1),
            alignment: .top
        ),
        count: columnCount
    )

    /// Room above the first row for a focused poster's lift, inside the grid's clip.
    private static let liftInset: CGFloat = 40

    var body: some View {
        // The title and sort pill stay put; the grid scrolls below them and never under
        // them or the sidebar's chip.
        VStack(alignment: .leading, spacing: 40 - Self.liftInset) {
            header
                .padding(.horizontal, Theme.Layout.margin)
            ScrollView(.vertical, showsIndicators: false) {
                page
                    .padding(.horizontal, Theme.Layout.margin)
                    .padding(.top, Self.liftInset)
                    .padding(.bottom, 100)
            }
            .reportsTabScroll()
            // Lifted posters may reach past the sides and the bottom; at the top, rows
            // scrolled up fade out under the header instead of sliding over it.
            .scrollClipDisabled()
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, Theme.Colors.background], startPoint: .top, endPoint: .bottom)
                        .frame(height: Self.liftInset)
                    Theme.Colors.background
                }
                .padding(.horizontal, -Theme.Layout.margin)
                .padding(.bottom, -200)
            }
        }
        .ignoresSafeArea(edges: .horizontal)
        .background(Theme.Colors.background.ignoresSafeArea())
        .task(id: sort.wrappedValue) {
            await reload()
        }
        .task(id: query) { await loadCatalog() }
        .task(id: chosen) { await loadFilters() }
        .onAppear { onScreen = true }
        .onDisappear { onScreen = false }
        .onChange(of: playback.completedSessions) {
            Task { await reload() }
        }
        .onChange(of: appState.libraryRevision) {
            // Watched marks changed on a page.
            Task { await reload() }
        }
    }

    private var header: some View {
        PageHeader(title: title, count: catalogs.isEmpty && list.total > 0 ? countText : "", switcher: switcher) {
            if chosen == nil {
                SegmentedPill(options: [
                    SegmentedPill<ItemSort>.Option(value: .recent, title: String(localized: "Recently Added", bundle: .localized)),
                    SegmentedPill<ItemSort>.Option(value: .title, title: String(localized: "By Title", bundle: .localized)),
                    SegmentedPill<ItemSort>.Option(value: .year, title: String(localized: "By Year", bundle: .localized)),
                ], selection: sort)
            } else {
                catalogPills
            }
        }
    }

    // MARK: catalogue

    private var catalogs: [AddonCatalogEntry] {
        addons.catalogs(kind.rawValue)
    }

    /// The catalogue on screen; nil: the library.
    private var chosen: AddonCatalogEntry? {
        catalogs.first { $0.addonId == addons.catalogChoice[kind.rawValue] }
    }

    /// «Library | <catalogue>», a segment for each; none without one.
    private var switcher: AnyView? {
        guard !catalogs.isEmpty else { return nil }
        let library = SegmentedPill<String>.Option(value: "", title: String(localized: "Library", bundle: .localized))
        return AnyView(
            SegmentedPill(
                options: [library] + catalogs.map { SegmentedPill<String>.Option(value: $0.addonId, title: $0.label) },
                selection: Binding(
                    get: { chosen?.addonId ?? "" },
                    set: { picked in
                        guard picked != chosen?.addonId ?? "" else { return }
                        genre = nil
                        sortChoice = nil
                        addons.catalogChoice[kind.rawValue] = picked.isEmpty ? nil : picked
                    }
                ),
                quiet: true
            )
        )
    }

    private var shownFilters: CatalogFilters {
        filters?.of == chosen?.addonId ? filters?.value ?? CatalogFilters() : CatalogFilters()
    }

    private var query: CatalogQuery? {
        chosen.map { CatalogQuery(addonId: $0.addonId, kind: kind.rawValue, genre: genre, sort: sortChoice) }
    }

    /// The genre pill and the pill of what to show (the addon's `sorts`: its sections, or an order); a pill with
    /// nothing to choose is not drawn.
    @ViewBuilder
    private var catalogPills: some View {
        let filters = shownFilters
        let sorts = filters.sorts(withGenre: genre)
        HStack(spacing: 24) {
            if !filters.genres.isEmpty {
                let all = String(localized: "All Genres", bundle: .localized)
                filterMenu("Genre", value: filters.genres.first { $0.id == genre }?.label ?? all, identifier: "catalog.genre") {
                    Picker("Genre", selection: Binding(get: { genre }, set: { genre = $0; sortChoice = nil })) {
                        Text(verbatim: all).tag(String?.none)
                        ForEach(filters.genres) { Text(verbatim: $0.label).tag(String?.some($0.id)) }
                    }
                }
            }
            if let first = sorts.first {
                filterMenu("Show Section", value: sorts.first { $0.id == sortChoice }?.label ?? first.label, identifier: "catalog.sort") {
                    Picker("Show Section", selection: Binding(get: { sortChoice ?? first.id }, set: { sortChoice = $0 })) {
                        ForEach(sorts) { Text(verbatim: $0.label).tag($0.id) }
                    }
                }
            }
        }
        .focusSection()
    }

    private func filterMenu(
        _ name: LocalizedStringKey, value: String, identifier: String, @ViewBuilder content: () -> some View
    ) -> some View {
        Menu {
            content()
                .pickerStyle(.inline)
        } label: {
            HStack(spacing: 14) {
                Text(verbatim: value)
                Image(systemName: "chevron.down")
                    .font(Theme.Typography.glyphMedium)
            }
        }
        .buttonStyle(PillButtonStyle(kind: .glass))
        .accessibilityLabel(Text(name))
        .accessibilityValue(Text(verbatim: value))
        .accessibilityIdentifier(identifier)
    }

    private func fetchPage(_ query: CatalogQuery, _ cursor: String?) async throws -> CatalogPage {
        guard let client = appState.client else { throw CancellationError() }
        return try await client.catalogItems(query, cursor: cursor)
    }

    private func loadCatalog() async {
        guard let query else { return }
        await catalog.load(query, fetch: fetchPage, describe: appState.message(for:))
    }

    private func loadFilters() async {
        guard let entry = chosen, filters?.of != entry.addonId, let client = appState.client else { return }
        // without them the grid is the addon's own default, with no pills
        if let found = try? await client.catalogFilters(addon: entry.addonId, kind: kind.rawValue) {
            filters = (entry.addonId, found)
        }
    }

    /// Select on an entry: the server's title page, or (no title certainly is it) the steps of the addon's way.
    private func open(_ item: CatalogItem) {
        guard opening == nil, let entry = chosen, let client = appState.client else { return }
        opening = item.ref
        Task {
            defer { opening = nil }
            do {
                let found = try await client.openCatalogItem(addon: entry.addonId, kind: kind.rawValue, ref: item.ref)
                // the page was left meanwhile: nothing opens over the next one
                guard onScreen, chosen == entry else { return }
                switch found {
                case .title(let tmdbId):
                    openRoute(.title(TitleRef(kind: kind.rawValue, tmdbId: tmdbId, title: item.title, year: item.year, poster: item.poster)))
                case .way(let wayId, let ref):
                    guard let way = addons.way(addon: entry.addonId, id: wayId) else {
                        await addons.load(using: appState, refresh: true)
                        return
                    }
                    let target = WayTarget(kind: kind.rawValue, tmdbId: 0, inLibrary: false)
                    addons.sheet = WayLaunch(way: way, target: target, card: card(item), ref: ref)
                }
            } catch {
                addons.report(error, appState: appState)
            }
        }
    }

    private func card(_ item: CatalogItem) -> Card {
        Card(id: 0, kind: kind, title: item.title, year: item.year, poster: item.poster, badges: item.badges, onServer: false)
    }

    @ViewBuilder
    private var page: some View {
        if chosen == nil {
            content
        } else {
            catalogContent
        }
    }

    @ViewBuilder
    private var catalogContent: some View {
        switch catalog.state {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 600)
        case .failed(let message):
            ErrorStateView(message: message) {
                Task { await catalog.retry(fetch: fetchPage, describe: appState.message(for:)) }
            }
            .frame(minHeight: 700)
        case .loaded:
            if catalog.items.isEmpty {
                EmptyStateView(
                    systemImage: kind == .series ? "tv" : "film", title: "Nothing Found",
                    message: genre == nil ? "The catalogue is empty." : "Try another genre."
                )
                .frame(minHeight: 700)
            } else {
                catalogGrid
            }
        }
    }

    private var catalogGrid: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: Theme.Layout.gridRowSpacing) {
            ForEach(catalog.items) { item in
                Button {
                    open(item)
                } label: {
                    PosterCard(card: card(item), width: Theme.Layout.gridPosterWidth)
                        .wayBusy(opening == item.ref)
                }
                .buttonStyle(CardButtonStyle())
                .accessibilityIdentifier("catalog.card")
                .onAppear {
                    Task { await catalog.more(after: item, fetch: fetchPage, describe: appState.message(for:)) }
                }
            }
        }
        .focusSection()
        .overlay(alignment: .bottom) {
            if catalog.isLoadingMore {
                ProgressView().offset(y: 80)
            }
        }
        // another query is another grid: it starts at its top
        .id(query)
    }

    private var countText: String {
        kind == .series
            ? String(localized: "\(list.total) shows", bundle: .localized)
            : String(localized: "\(list.total) movies", bundle: .localized)
    }

    @ViewBuilder
    private var content: some View {
        switch list.state {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 600)
        case .failed(let message):
            ErrorStateView(message: message) {
                Task { await reload() }
            }
            .frame(minHeight: 700)
        case .loaded:
            if list.items.isEmpty {
                EmptyStateView(
                    systemImage: kind == .series ? "tv" : "film",
                    title: kind == .series ? "No shows yet" : "No movies yet",
                    message: "Add them to the server's media folders and scan the library."
                )
                .frame(minHeight: 700)
            } else {
                grid
            }
        }
    }

    private var grid: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: Theme.Layout.gridRowSpacing) {
            ForEach(list.items, id: \.uniqueKey) { card in
                NavigationLink(value: card.route) {
                    PosterCard(card: card, width: Theme.Layout.gridPosterWidth)
                }
                .buttonStyle(CardButtonStyle())
                .playsOnPlayPause(card)
                .task { await list.loadMoreIfNeeded(after: card, using: appState) }
            }
        }
        .focusSection()
        .overlay(alignment: .bottom) {
            if list.isLoadingMore {
                ProgressView().offset(y: 80)
            }
        }
    }
}
