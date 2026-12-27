import AntresolKit
import Observation
import SwiftUI

/// Loads the page of a movie or show the library does not have (`GET /api/title/{kind}/{tmdbId}`)
/// and, for a show, its episodes (`/api/tracking/series/{tmdbId}/episodes`) when the server has them.
@MainActor
@Observable
final class TitleDetailModel {
    enum State {
        case loading
        case loaded(TitleInfo)
        case failed(String)
    }

    let ref: TitleRef
    private(set) var state: State = .loading
    /// A show's seasons and episodes, nil without a list (a movie, or none known).
    private(set) var guide: EpisodeGuide?
    /// A show's episodes as far as the offers need them; empty without a list.
    private(set) var offerEpisodes: [OfferRules.Episode] = []
    /// A Family member's own mark in an addon's history of the title (`x/app/own`), to go back to; nil for none.
    private(set) var ownMark: OwnMarkReturn?
    /// «Вернуться к своей отметке» is under way.
    private(set) var returningToOwnMark = false
    /// The other profiles' places in the title (`GET /api/title/{kind}/{tmdbId}/family`): empty for a kid, an older
    /// core, a title the library has (its own page shows them) and when nobody else has started it.
    private(set) var family: [FamilyMember] = []
    /// The grouping and the open season of a show's page.
    let place = GuidePlace()

    init(ref: TitleRef) {
        self.ref = ref
    }

    var info: TitleInfo? {
        if case .loaded(let info) = state { return info }
        return nil
    }

    /// What the ways are called for: the title, off the library unless the server says it has it.
    var target: WayTarget {
        info?.target ?? WayTarget(kind: ref.kind, tmdbId: ref.tmdbId, inLibrary: false)
    }

    /// «Family»: asked for beside the page, never holding it up. A kid is not asked; a failed refresh keeps what was shown.
    func loadFamily(using appState: AppState) async {
        guard let client = appState.client, appState.currentUser?.isKid != true else { return }
        guard let members = try? await client.titleFamily(kind: ref.kind, tmdbId: ref.tmdbId), !Task.isCancelled else { return }
        family = members
    }

    /// Asks the addons that play the title for this profile's own mark in their history; the first that has one is
    /// offered. An addon that keeps no marks (no route), or does not answer, offers none.
    func loadOwnMark(addons: [String], using appState: AppState) async {
        guard let client = appState.client, appState.currentUser?.isKid != true else { return }
        let target = target
        for addon in addons {
            let answer = try? await client.addonOwn(addon: addon, target: target)
            guard !Task.isCancelled else { return }
            if let back = OwnMarkReturn.addon(answer, addon: addon, target: target) {
                ownMark = back
                return
            }
        }
        ownMark = nil
    }

    /// «Вернуться к своей отметке»: the addon's history of the title goes back to the own mark; true when it did. A
    /// refusal (409: nothing to go back to) shows the server's words.
    func returnToOwnMark(using appState: AppState) async -> Bool {
        guard let back = ownMark, let client = appState.client, !returningToOwnMark else { return false }
        returningToOwnMark = true
        defer { returningToOwnMark = false }
        do {
            _ = try await client.returnToOwnMark(back)
            ownMark = nil
            return true
        } catch {
            if let message = appState.message(for: error) { appState.showNotice(message) }
            return false
        }
    }

    /// The show's episodes; again after playback, so the next one is offered.
    func loadGuide(using appState: AppState) async {
        // Any failure (a title the age filter hides, an older server) leaves no episode list.
        guard let client = appState.client, info?.kind == "series",
              let tracking = try? await client.trackingEpisodes(kind: .series, tmdbId: ref.tmdbId), !Task.isCancelled else { return }
        let guide = EpisodeGuide(library: [], tracking: tracking, today: EpisodeGuide.day(Date()))
        self.guide = guide
        offerEpisodes = tracking.episodes.map {
            OfferRules.Episode(season: $0.season, number: $0.number, airDate: $0.airDate, watched: $0.watched,
                               started: ($0.positionSec ?? 0) > 0)
        }
        place.update(guide, tmdbId: ref.tmdbId, preferredItemId: nil)
    }

    func load(using appState: AppState) async {
        guard let client = appState.client else { return }
        if case .failed = state { state = .loading }
        do {
            let info = try await client.titleInfo(kind: ref.kind, tmdbId: ref.tmdbId)
            guard !Task.isCancelled else { return }
            state = .loaded(info)
            guard info.kind == "series" else { return }
            await loadGuide(using: appState)
        } catch {
            guard !Task.isCancelled else { return }
            let message = appState.message(for: error)
            if info == nil, let message { state = .failed(message) }
        }
    }
}

/// The page of a movie or show the library does not have: the artwork-tinted header with what the
/// server knows of it and the addons' ways («Play» runs the way chosen for the title, a chevron beside
/// it opens the menu of the ways; a way that keeps a copy has its ring), then a show's seasons with a
/// long-press menu of ways on each episode, and the cast.
struct TitleDetailView: View {
    let ref: TitleRef

    @Environment(AppState.self) private var appState
    @Environment(AddonWays.self) private var addons
    @Environment(PlaybackCoordinator.self) private var playback
    @State private var model: TitleDetailModel
    @State private var wayStates = WayStateModel()
    @State private var showsFamily = false
    @State private var familySheet = SheetWatch()
    @Environment(KidRequests.self) private var requests
    /// What can start the title (the server's offers), and its list behind the arrow.
    @State private var offers: BestOffer?
    @State private var showsOffers = false
    @State private var listChoice: OfferListChoice?
    @State private var onScreen = false
    @Environment(\.scenePhase) private var scenePhase

    init(ref: TitleRef) {
        self.ref = ref
        _model = State(initialValue: TitleDetailModel(ref: ref))
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: Theme.Layout.shelfSpacing) {
                header
                if model.guide?.seasons.isEmpty == false {
                    TitleSeasonSection(model: model, card: card)
                }
                if let cast = model.info?.cast, !cast.isEmpty {
                    CastRow(cast: cast)
                }
            }
            .padding(.bottom, 100)
        }
        .ignoresSafeArea(edges: [.top, .horizontal])
        .background(Theme.Colors.background.ignoresSafeArea())
        .task { await model.load(using: appState) }
        .task(id: model.info?.kidRequest != nil) { if model.info?.kidRequest != nil { await requests.load(using: appState) } }
        .task(id: WayPollKey(target: model.target, snapshot: addons.snapshot, revision: addons.revision)) {
            await wayStates.poll(target: model.target, ways: addons.ways(for: model.target), using: appState)
        }
        .task(id: WayPollKey(target: model.target, snapshot: addons.snapshot, revision: playback.completedSessions)) {
            await model.loadOwnMark(addons: watchAddons, using: appState)
        }
        .task(id: playback.completedSessions) { await model.loadFamily(using: appState) }
        .onChange(of: playback.completedSessions) { Task { await model.loadGuide(using: appState) } }
        .onAppear {
            onScreen = true
            updateOffers()
        }
        .onDisappear { onScreen = false }
        .onChange(of: offerSubject) { updateOffers() }
        .onChange(of: addons.snapshot) { updateOffers() }
        .onChange(of: offersVisible) { _, visible in offers?.setVisible(visible) }
        // a way's own chooser run for this title is a choice by hand
        .onChange(of: addons.chooserRun) { _, run in
            guard let run, run.target.kind == model.target.kind, run.target.tmdbId == model.target.tmdbId else { return }
            offers?.chose(way: run.wayId)
        }
        .sheet(isPresented: $showsOffers, onDismiss: offerListClosed) {
            if let offers, let menu = addons.menu(for: model.target) {
                OfferListView(title: card.title, offers: offers, menu: menu) {
                    listChoice = $0
                    showsOffers = false
                }
            }
        }
        .sheet(isPresented: $showsFamily, onDismiss: familySheet.dismissed) {
            if let line = familyLine {
                FamilySheetView(title: card.title, line: line, jump: continueFrom)
                    .onAppear { familySheet.appeared() }
            }
        }
    }

    // MARK: offers

    /// What offers are asked for: the movie, or the show's next episode; nil for a title the library has, a kid,
    /// or without a way to watch.
    private var offerSubject: OfferSubject? {
        guard appState.currentUser?.isKid != true, let info = model.info, !info.inLibrary, info.kidRequest == nil else { return nil }
        var subject = OfferSubject(target: model.target)
        if info.kind == "series" {
            guard let next = OfferRules.episode(of: model.offerEpisodes, today: EpisodeGuide.day(Date())) else { return nil }
            subject = OfferSubject(
                target: model.target.episode(season: next.episode.season, episode: next.episode.number, inLibrary: false),
                seen: next.seen
            )
        }
        return addons.ways(for: subject.target, role: .watch).isEmpty ? nil : subject
    }

    /// Offers are asked only while the page is the one on screen.
    private var offersVisible: Bool {
        (onScreen || showsOffers) && scenePhase == .active && playback.presented == nil && playback.presentedWay == nil
            && playback.presentedChannel == nil && playback.presentedTrailer == nil
    }

    private func updateOffers() {
        let subject = offerSubject
        if offers == nil {
            guard subject != nil else { return }
            offers = BestOffer.page(card: { card }, appState: appState, addons: addons, playback: playback)
        }
        offers?.ways = subject.map { addons.ways(for: $0.target, role: .watch) } ?? []
        offers?.attach(subject)
        offers?.setVisible(offersVisible)
    }

    private func offerListClosed() {
        guard let choice = listChoice else { return }
        listChoice = nil
        switch choice {
        case .offer(let row):
            offers?.pick(row)
        case .way(let way):
            addons.remember(way, for: model.target)
            offers?.chose(way: way.id)
            addons.start(WayLaunch(way: way, target: model.target, card: card), choose: false, appState: appState, playback: playback)
        case .audioAndQuality(let way):
            offers?.stopWaiting()
            addons.start(WayLaunch(way: way, target: model.target, card: card), choose: true, appState: appState, playback: playback)
        }
    }

    // MARK: Family

    /// «Family»: where the other profiles stopped here (in an addon's history); nothing when nobody has.
    private var familyLine: FamilyLine? {
        FamilyKind(ItemKind(rawValue: ref.kind)).flatMap { FamilyLine(model.family, kind: $0) }
    }

    /// The way and what it is called for to play `member`'s place: the episode they are at when it starts from its own
    /// start (a next episode, or one not started: the way must run for one episode), else the title (their position is
    /// this profile's own record once taken, and the addon goes on from it).
    private func wayToContinue(from member: FamilyMember) -> (AddonWay, WayTarget)? {
        let title = model.target
        if !member.adopts, let season = member.season, let episode = member.episode {
            let target = title.episode(season: season, episode: episode, inLibrary: false)
            if let way = addons.watchWay(of: member.addonId, for: target) { return (way, target) }
        }
        return addons.watchWay(of: member.addonId, for: title).map { ($0, title) }
    }

    /// «Continue from Their Place»: their place in the addon's history becomes this profile's own (theirs is never
    /// written), the sheet closes, and the addon's way plays it on from there at once. A next episode, or one not
    /// started, takes nothing and plays that episode.
    private func continueFrom(_ member: FamilyMember) async throws {
        guard let client = appState.client else { return }
        // The way that plays the place is the addon's that has it; asked for before anything is written.
        guard let (way, wayTarget) = wayToContinue(from: member) else { throw FamilyJumpError.noWay }
        if member.adopts {
            try await client.adoptTitle(kind: ref.kind, tmdbId: ref.tmdbId, userId: member.userId, addonId: member.addonId)
        }
        showsFamily = false
        // a player does not come up over a sheet that is still closing
        await familySheet.gone()
        addons.start(WayLaunch(way: way, target: wayTarget, card: card), choose: false, appState: appState, playback: playback)
    }

    /// The title's artwork card: what the page was opened with, then what the server says.
    private var card: Card {
        guard let info = model.info else { return ref.card }
        return Card(
            id: 0, kind: ItemKind(rawValue: info.kind), title: info.title.isEmpty ? ref.title : info.title,
            year: info.year ?? ref.year, poster: info.poster.isEmpty ? ref.poster : info.poster,
            backdrop: info.backdrop, logo: info.logo, onServer: info.inLibrary
        )
    }

    private var failureMessage: String? {
        if case .failed(let message) = model.state { return message }
        return nil
    }

    private var header: some View {
        ZStack(alignment: .bottomLeading) {
            HeroBackground(card: card)
            VStack(alignment: .leading, spacing: 20) {
                Text(verbatim: eyebrow)
                    .font(Theme.Typography.eyebrow)
                    .tracking(2)
                    .textCase(.uppercase)
                    .foregroundStyle(Theme.Colors.label2)
                    .lineLimit(1)
                TitleArt(title: card.title, logo: card.logo, box: Theme.TitleLogo.page)
                if !metaLine.isEmpty {
                    Text(verbatim: metaLine)
                        .font(Theme.Typography.meta)
                        .foregroundStyle(Theme.Colors.label2)
                        .lineLimit(1)
                }
                if let overview = overview, !overview.isEmpty {
                    Text(verbatim: overview)
                        .font(Theme.Typography.body)
                        .foregroundStyle(Theme.Colors.label)
                        .lineLimit(3)
                        .frame(maxWidth: 1100, alignment: .leading)
                        .padding(.top, 4)
                }
                actions
                    .padding(.top, 16)
                if let line = familyLine {
                    Button {
                        showsFamily = true
                    } label: {
                        FamilyLineLabel(line: line)
                    }
                    .buttonStyle(FamilyLineButtonStyle())
                    .accessibilityIdentifier("family.line")
                }
                if let message = failureMessage {
                    Text(verbatim: message)
                        .font(Theme.Typography.meta)
                        .foregroundStyle(Theme.Colors.red)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.Layout.margin)
            .padding(.bottom, 40)
        }
        .frame(
            maxWidth: .infinity,
            minHeight: headerHeight,
            maxHeight: headerHeight,
            alignment: .bottomLeading
        )
    }

    /// A show's header is shorter so the season row peeks in.
    private var headerHeight: CGFloat {
        ref.kind == "series" ? Theme.Layout.detailHeaderHeight - 100 : Theme.Layout.detailHeaderHeight
    }

    private var overview: String? {
        model.info?.overview
    }

    private var eyebrow: String {
        ref.kind == "series" ? String(localized: "Show", bundle: .localized) : ItemKind.movie.displayName
    }

    private var metaLine: String {
        var parts: [String] = []
        if let year = card.year { parts.append(String(year)) }
        if let info = model.info {
            if info.kind == "series", !info.seasons.isEmpty {
                parts.append(String(localized: "\(info.seasons.count) seasons", bundle: .localized))
            }
            if let runtime = info.runtime, runtime > 0 {
                parts.append(VideoDetailView.duration(minutes: runtime))
            }
            if let rating = info.rating, !rating.isEmpty { parts.append(rating) }
            parts.append(contentsOf: info.genres.prefix(3))
        }
        return parts.joined(separator: " · ")
    }

    /// The addons that play the title, each once, in the order of their ways.
    private var watchAddons: [String] {
        var seen = Set<String>()
        return addons.ways(for: model.target, role: .watch).map(\.addonId).filter { seen.insert($0).inserted }
    }

    /// «Вернуться к своей отметке С1 Э2 0:43»: the addon's history goes back to the own mark, then its way runs at once
    /// (it goes on from there).
    @ViewBuilder
    private var ownMarkButton: some View {
        if let own = model.ownMark {
            Button {
                Task {
                    guard let addon = own.addon, await model.returnToOwnMark(using: appState) else { return }
                    guard let way = addons.watchWay(of: addon, for: model.target) else { return }
                    addons.start(WayLaunch(way: way, target: model.target, card: card), choose: false, appState: appState, playback: playback)
                }
            } label: {
                Label {
                    Text("Back to My Mark \(FamilyText.ownPlace(own.place))")
                } icon: {
                    if model.returningToOwnMark {
                        ProgressView()
                    } else {
                        Image(systemName: "bookmark.fill")
                    }
                }
            }
            .buttonStyle(PillButtonStyle(kind: .glass))
            .accessibilityIdentifier("title.ownMark")
        }
    }

    @ViewBuilder
    private var actions: some View {
        ActionRow {
            // A kid's page: «Ask a Parent» in place of every other action.
            if let info = model.info, let state = info.kidRequest {
                RequestActions(ask: KidRequestAsk(kind: info.kind, tmdbId: info.tmdbId, title: card.title), state: state)
            }
            WayWatchButtons(target: model.target, card: card, hasPlay: false, offers: offers) { showsOffers = true }
            if let instead = offers?.instead {
                InsteadButton(instead: instead, action: instead.start)
            }
            ownMarkButton
            WayKeepButtons(target: model.target, card: card, states: wayStates)
            // The library has it after all (added since the search): its own page plays it.
            if let info = model.info, info.inLibrary, let itemId = info.libraryItemId, itemId > 0 {
                NavigationLink(value: Route.item(Card(id: itemId, kind: ItemKind(rawValue: info.kind), title: card.title, poster: card.poster))) {
                    Label("Details", systemImage: "info.circle")
                }
                .buttonStyle(PillButtonStyle(kind: .glass))
            }
            if failureMessage != nil {
                Button {
                    Task { await model.load(using: appState) }
                } label: {
                    Label("Try Again", systemImage: "arrow.clockwise")
                }
                .buttonStyle(PillButtonStyle(kind: .glass))
            }
        }
    }
}

/// A show's seasons: the season pill (for an anime, over it the «View» pill: its own seasons or TMDB's) and a row
/// of episode cards. Select plays an episode with the way chosen for the show (else the first that watches), as
/// Play would; a long press opens the menu of the ways offered for it. An episode still to air has none.
private struct TitleSeasonSection: View {
    let model: TitleDetailModel
    let card: Card

    @Environment(AppState.self) private var appState
    @Environment(PlaybackCoordinator.self) private var playback
    @Environment(AddonWays.self) private var addons

    var body: some View {
        if let guide = model.guide, let group = model.place.current(in: guide) {
            VStack(alignment: .leading, spacing: 28) {
                GuideSelector(guide: guide, place: model.place, current: group, tmdbId: model.ref.tmdbId)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: Theme.Layout.cardSpacing) {
                        ForEach(group.rows) { row in
                            cell(for: row)
                        }
                    }
                    .padding(.horizontal, Theme.Layout.margin)
                    .padding(.vertical, 24)
                }
                .scrollClipDisabled()
                .focusSection()
            }
        }
    }

    private func cell(for row: GuideRow) -> some View {
        let episode = row.episode
        let target = wayTarget(for: episode)
        return Button {
            if let target, let way = addons.menu(for: target)?.defaultWay {
                addons.start(WayLaunch(way: way, target: target, card: wayCard(for: episode)), choose: false, appState: appState, playback: playback)
            }
        } label: {
            EpisodeCardView(guide: episode, playable: target.map { addons.menu(for: $0) != nil } ?? false, numbered: row)
                .wayBusy(target.map { addons.isRunning(for: $0) } ?? false)
        }
        .buttonStyle(CardButtonStyle())
        .contextMenu {
            if let target {
                EpisodeWayMenu(target: target, card: wayCard(for: episode))
            }
        }
    }

    private func wayTarget(for episode: GuideEpisode) -> WayTarget? {
        guard episode.state != .upcoming else { return nil }
        return model.target.episode(season: episode.season, episode: episode.number, inLibrary: episode.card != nil)
    }

    /// The show's card with the episode's code as its context line.
    private func wayCard(for episode: GuideEpisode) -> Card {
        var card = card
        card.subtitle = String(localized: "S\(episode.season), E\(episode.number)", bundle: .localized)
        return card
    }
}

/// A place the sheet cannot continue from: no way of the addon that has it plays the title here.
private enum FamilyJumpError: Error {
    case noWay
}
