import AntresolKit
import SwiftUI

/// The page of a movie, series, season or episode: an artwork-tinted header with the
/// eyebrow, title, meta line, badges, overview and actions; then seasons and episodes
/// (series), cast, and an About panel with the file details.
struct VideoDetailView: View {
    let card: Card

    @Environment(AppState.self) private var appState
    @Environment(PlaybackCoordinator.self) private var playback
    @Environment(AddonWays.self) private var addons
    @State private var model: VideoDetailModel
    @State private var wayStates = WayStateModel()
    @FocusState private var focusedButton: HeaderButton?
    @Environment(\.claimsFocusOnAppear) private var claimsFocusOnAppear
    @State private var didClaimFocus = false
    @State private var choosingVersion = false
    @State private var showsFamily = false

    enum HeaderButton: Hashable {
        case play
    }

    init(card: Card) {
        self.card = card
        _model = State(initialValue: VideoDetailModel(card: card))
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: Theme.Layout.shelfSpacing) {
                header
                if let detail = model.detail {
                    if detail.kind == .series, model.guide?.seasons.isEmpty == false {
                        SeasonSection(model: model)
                    }
                    if !detail.cast.isEmpty {
                        CastRow(cast: detail.cast)
                    }
                    AboutPanel(detail: detail)
                }
            }
            .padding(.bottom, 100)
        }
        .ignoresSafeArea(edges: [.top, .horizontal])
        .background(Theme.Colors.background.ignoresSafeArea())
        // userInitiated: also when focus comes in from the sidebar (a Top Shelf link
        // opened at launch), not only when the page first takes focus.
        .defaultFocus($focusedButton, .play, priority: .userInitiated)
        .task {
            // tvOS 17 (top tab bar): a linked page opens with focus on the tab bar, where
            // Menu would leave the app, so move it to Play once the page is on screen.
            if #available(tvOS 18.0, *) { return }
            guard claimsFocusOnAppear, !didClaimFocus else { return }
            didClaimFocus = true
            try? await Task.sleep(for: .milliseconds(400))
            focusedButton = .play
        }
        .task(id: card.uniqueKey) { await model.load(using: appState) }
        .task(id: card.uniqueKey) { await model.loadTrailers(using: appState) }
        .task(id: card.uniqueKey) { await model.loadFamily(using: appState) }
        .task(id: WayPollKey(target: model.wayTarget, snapshot: addons.snapshot, revision: addons.revision)) {
            guard let target = model.wayTarget else { return }
            await wayStates.poll(target: target, ways: addons.ways(for: target), using: appState)
        }
        .onChange(of: playback.completedSessions) {
            Task { await model.load(using: appState) }
            Task { await model.loadFamily(using: appState) }
        }
        .sheet(isPresented: $showsFamily) {
            if let line = familyLine {
                FamilySheetView(title: shownCard.title, line: line, jump: continueFrom)
            }
        }
    }

    /// The loaded detail's card, or the card the page was opened with.
    private var shownCard: Card {
        model.detail?.card ?? card
    }

    private var isSeries: Bool {
        shownCard.kind == .series || card.kind == .season
    }

    // MARK: Header

    private var header: some View {
        ZStack(alignment: .bottomLeading) {
            HeroBackground(card: shownCard)
            VStack(alignment: .leading, spacing: 20) {
                if !eyebrow.isEmpty {
                    Text(verbatim: eyebrow)
                        .font(Theme.Typography.eyebrow)
                        .tracking(2)
                        .textCase(.uppercase)
                        .foregroundStyle(Theme.Colors.label2)
                        .lineLimit(1)
                }
                Text(verbatim: shownCard.title)
                    .font(Theme.Typography.heroTitle)
                    .foregroundStyle(Theme.Colors.label)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .softShadow(Theme.Shadow.title)
                    .frame(maxWidth: 1400, alignment: .leading)
                if !metaLine.isEmpty {
                    Text(verbatim: metaLine)
                        .font(Theme.Typography.meta)
                        .foregroundStyle(Theme.Colors.label2)
                        .lineLimit(1)
                }
                if !shownCard.badges.isEmpty {
                    BadgeRow(badges: shownCard.badges)
                }
                if let overview = model.detail?.overview, !overview.isEmpty {
                    Text(verbatim: overview)
                        .font(Theme.Typography.body)
                        .foregroundStyle(Theme.Colors.label)
                        .lineLimit(3)
                        .frame(maxWidth: 1100, alignment: .leading)
                        .padding(.top, 4)
                }
                if let resume = resumeInfo {
                    HStack(spacing: 20) {
                        ProgressCapsule(value: resume.fraction, height: 8)
                            .frame(width: 360)
                        Text(verbatim: resume.label)
                            .font(Theme.Typography.meta)
                            .foregroundStyle(Theme.Colors.label2)
                    }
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
                if let message = model.actionError ?? failureMessage {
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

    /// Series pages keep the header shorter so the season row peeks in.
    private var headerHeight: CGFloat {
        isSeries ? Theme.Layout.detailHeaderHeight - 100 : Theme.Layout.detailHeaderHeight
    }

    private var failureMessage: String? {
        if case .failed(let message) = model.state { return message }
        return nil
    }

    private var eyebrow: String {
        if shownCard.kind == .episode, !shownCard.subtitle.isEmpty {
            return shownCard.subtitle
        }
        if shownCard.kind == .series {
            return String(localized: "Show", bundle: .localized)
        }
        return shownCard.kind.displayName
    }

    private var metaLine: String {
        var parts: [String] = []
        if let year = shownCard.year { parts.append(String(year)) }
        if let detail = model.detail {
            if detail.kind == .series, !detail.seasons.isEmpty {
                parts.append(String(localized: "\(detail.seasons.count) seasons", bundle: .localized))
            }
            if let runtime = detail.runtime, runtime > 0 {
                parts.append(Self.duration(minutes: runtime))
            } else if let ms = detail.primaryFile?.durationMs, ms > 0 {
                parts.append(Self.duration(minutes: max(1, Int((Double(ms) / 60_000).rounded()))))
            }
            if let rating = detail.rating, !rating.isEmpty { parts.append(rating) }
            parts.append(contentsOf: detail.genres.prefix(3))
        } else if !shownCard.subtitle.isEmpty, shownCard.kind != .episode {
            parts.append(shownCard.subtitle)
        }
        return parts.joined(separator: " · ")
    }

    private var resumeInfo: (fraction: Double, label: String)? {
        guard model.canResume, let progress = model.progress, progress.durationMs > 0 else { return nil }
        let remaining = max(0, progress.durationMs - progress.positionMs)
        let minutes = max(1, Int((Double(remaining) / 60_000).rounded()))
        return (Double(progress.positionMs) / Double(progress.durationMs), String(localized: "\(minutes) min left", bundle: .localized))
    }

    static func duration(minutes: Int) -> String {
        let hours = minutes / 60
        let rest = minutes % 60
        if hours > 0 {
            return rest > 0 ? String(localized: "\(hours) h \(rest) min", bundle: .localized) : String(localized: "\(hours) h", bundle: .localized)
        }
        return String(localized: "\(minutes) min", bundle: .localized)
    }

    // MARK: Family

    /// «Family»: the other profiles' places here; nothing when nobody has progress.
    private var familyLine: FamilyLine? {
        FamilyKind(shownCard.kind).flatMap { FamilyLine(model.family, kind: $0) }
    }

    /// «Play from their place»: takes the member's position as this profile's own (the server
    /// copies it, theirs is never written), closes the list, and plays from the saved position.
    /// A next episode (or one not started) plays from its start, taking nothing.
    private func continueFrom(_ member: FamilyMember) async throws {
        guard let client = appState.client else { return }
        if member.adopts { try await client.adoptProgress(itemId: member.itemId, userId: member.userId) }
        showsFamily = false
        // a player does not come up over a sheet that is still closing
        try? await Task.sleep(for: .milliseconds(600))
        playback.play(familyCard(member), from: member.adopts ? .resume : .beginning, familyOffer: .none)
    }

    /// What the member's place plays: this page's movie or episode, or the series' episode they are at.
    private func familyCard(_ member: FamilyMember) -> Card {
        if member.itemId == shownCard.id { return shownCard }
        if let episode = model.detail?.seasons.lazy.flatMap(\.episodes).first(where: { $0.id == member.itemId }) { return episode.card }
        return Card(id: member.itemId, kind: .episode, title: member.title, seriesId: model.detail?.id, season: member.season, episode: member.episode)
    }

    // MARK: Actions

    @ViewBuilder
    private var actions: some View {
        ActionRow {
            if isSeries {
                seriesActions
            } else {
                playableActions
            }
            if model.detail == nil, failureMessage != nil {
                Button {
                    Task { await model.load(using: appState) }
                } label: {
                    Label("Try Again", systemImage: "arrow.clockwise")
                }
                .buttonStyle(PillButtonStyle(kind: .glass))
            }
        }
    }

    @ViewBuilder
    private var playableActions: some View {
        let detail = model.detail
        let hasFile = detail.map { !$0.files.isEmpty } ?? true
        let wayTarget = shownCard.kind == .movie ? model.wayTarget : nil
        // A movie the library has no file of: the addons' ways come first.
        if let wayTarget, !hasFile {
            WayWatchButtons(target: wayTarget, card: shownCard, hasPlay: false)
        }
        Button {
            // the page offers the own mark itself: the player does not ask again
            playback.play(shownCard, from: .resume, asksOwnMark: model.ownMark == nil)
        } label: {
            if let family = model.viaFamily, model.canResume, let progress = model.progress {
                Label("Continue from \(PlaybackTime.clock(ResumePolicy.videoStartSec(progress))) · \(family)", systemImage: "play.fill")
            } else {
                Label(model.canResume ? LocalizedStringKey("Resume") : LocalizedStringKey("Play"), systemImage: "play.fill")
            }
        }
        .buttonStyle(PillButtonStyle(kind: .primary))
        .focused($focusedButton, equals: .play)
        .disabled(!hasFile)

        ownMarkButton

        if model.canResume {
            Button {
                playback.play(shownCard, from: .beginning)
            } label: {
                Label("Restart", systemImage: "arrow.counterclockwise")
            }
            .buttonStyle(PillButtonStyle(kind: .glass))
        }

        if let files = detail?.files, files.count > 1 {
            Button {
                choosingVersion = true
            } label: {
                Label("Versions", systemImage: "square.stack")
            }
            .buttonStyle(PillButtonStyle(kind: .glass))
            .confirmationDialog("Play Version", isPresented: $choosingVersion, titleVisibility: .visible) {
                ForEach(files) { file in
                    Button(Self.versionLabel(file)) {
                        playback.play(shownCard, from: .resume, fileId: file.id)
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
        }

        if let wayTarget, hasFile {
            WayWatchButtons(target: wayTarget, card: shownCard, hasPlay: true)
        }

        if shownCard.kind == .movie {
            trailerButton
            watchlistButton
        }

        if let wayTarget {
            WayKeepButtons(target: wayTarget, card: shownCard, states: wayStates)
        }

        if let detail {
            Button {
                Task { await model.setWatched(itemId: detail.id, !model.isWatched, using: appState) }
            } label: {
                Label(model.isWatched ? LocalizedStringKey("Watched") : LocalizedStringKey("Mark as Watched"), systemImage: model.isWatched ? "checkmark.circle.fill" : "checkmark.circle")
            }
            .buttonStyle(PillButtonStyle(kind: .glass))
            .disabled(model.busy.contains(.watched(detail.id)))
        }

        if shownCard.kind == .episode, let series = seriesCard {
            NavigationLink(value: Route.item(series)) {
                Label("Go to Show", systemImage: "tv")
            }
            .buttonStyle(PillButtonStyle(kind: .glass))
        }
    }

    @ViewBuilder
    private var seriesActions: some View {
        let next = nextEpisode
        Button {
            // the app picks the episode: where the others are in the series is worth offering; the page offers the own
            // mark itself, so the player does not ask again
            playback.play(next?.card ?? shownCard, from: .resume, familyOffer: .series, asksOwnMark: model.ownMark == nil)
        } label: {
            Label {
                if let family = model.viaFamily, (next?.progress ?? 0) > 0 {
                    Text(verbatim: Self.playTitle(for: next) + " · " + family)
                } else {
                    Text(verbatim: Self.playTitle(for: next))
                }
            } icon: {
                Image(systemName: "play.fill")
            }
        }
        .buttonStyle(PillButtonStyle(kind: .primary))
        .focused($focusedButton, equals: .play)
        .disabled(model.detail != nil && next == nil)

        ownMarkButton

        if let wayTarget = model.wayTarget {
            WayWatchButtons(target: wayTarget, card: shownCard, hasPlay: next != nil || model.detail == nil)
        }

        trailerButton
        watchlistButton

        if let wayTarget = model.wayTarget {
            WayKeepButtons(target: wayTarget, card: shownCard, states: wayStates)
        }

        if let detail = model.detail {
            let watched = model.isSeriesWatched
            Button {
                Task { await model.setWatched(itemId: detail.id, !watched, using: appState) }
            } label: {
                Label(watched ? LocalizedStringKey("Watched") : LocalizedStringKey("Mark as Watched"), systemImage: watched ? "checkmark.circle.fill" : "checkmark.circle")
            }
            .buttonStyle(PillButtonStyle(kind: .glass))
            .disabled(model.busy.contains(.watched(detail.id)))
        }
    }

    /// «Вернуться к своей отметке С1 Э2 0:43»: a Family member's own place, from before the Family's watching moved
    /// it. The marks go back (the library's and the addons' of this title), then the mark's episode plays from there.
    @ViewBuilder
    private var ownMarkButton: some View {
        if let own = model.ownMark {
            Button {
                Task { await returnToOwnMark() }
            } label: {
                Label {
                    Text("Back to My Mark \(FamilyText.ownPlace(own.place))")
                } icon: {
                    if model.busy.contains(.ownMark) {
                        ProgressView()
                    } else {
                        Image(systemName: "bookmark.fill")
                    }
                }
            }
            .buttonStyle(PillButtonStyle(kind: .glass))
            .accessibilityIdentifier("detail.ownMark")
        }
    }

    private func returnToOwnMark() async {
        var seen = Set<String>()
        let ways = model.wayTarget.map { addons.ways(for: $0, role: .watch).map(\.addonId).filter { seen.insert($0).inserted } } ?? []
        guard let start = await model.returnToOwnMark(addons: ways, using: appState) else { return }
        switch start {
        case .item(let id, let positionSec):
            playback.play(ownCard(id), from: .at(positionSec), familyOffer: .none, asksOwnMark: false)
        case .series(let id):
            let series = model.detail?.id == id ? shownCard : Card(id: id, kind: .series, title: shownCard.title)
            playback.play(series, from: .resume, familyOffer: .none, asksOwnMark: false)
        case .way:
            break
        }
    }

    /// The page's movie or episode, or the series' episode of the mark.
    private func ownCard(_ id: Int) -> Card {
        if id == shownCard.id { return shownCard }
        if let episode = model.detail?.seasons.lazy.flatMap(\.episodes).first(where: { $0.id == id }) { return episode.card }
        return Card(id: id, kind: .episode, title: shownCard.title, seriesId: model.detail?.seriesId ?? model.detail?.id)
    }

    @ViewBuilder
    private var trailerButton: some View {
        if !model.trailers.isEmpty {
            TrailerButton(trailers: model.trailers, card: card)
        }
    }

    private var watchlistButton: some View {
        let inWatchlist = model.detail?.inWatchlist ?? false
        return Button {
            Task { await model.toggleWatchlist(using: appState) }
        } label: {
            Label("Watchlist", systemImage: inWatchlist ? "checkmark" : "plus")
        }
        .buttonStyle(PillButtonStyle(kind: .glass))
        .disabled(model.detail == nil || model.busy.contains(.watchlist))
        .accessibilityValue(Text(inWatchlist ? LocalizedStringKey("In Watchlist") : LocalizedStringKey("Not in Watchlist")))
    }

    /// The server's next episode, else the first one.
    private var nextEpisode: EpisodeCard? {
        guard let detail = model.detail else { return nil }
        return detail.next ?? detail.seasons.first?.episodes.first
    }

    /// "Play S1, E1" or "Resume S1, E2" for a series' next episode (Home's hero too).
    static func playTitle(for episode: EpisodeCard?) -> String {
        guard let episode else { return String(localized: "Play", bundle: .localized) }
        let code = String(localized: "S\(episode.seasonNo), E\(episode.episodeNo)", bundle: .localized)
        return episode.progress > 0
            ? String(localized: "Resume \(code)", bundle: .localized)
            : String(localized: "Play \(code)", bundle: .localized)
    }

    /// "4K · Movie.Name.2160p.mkv", for the version picker.
    static func versionLabel(_ file: FileInfo) -> String {
        [file.resolution, file.name].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
    }

    /// The parent show of an episode, for "Go to Show".
    private var seriesCard: Card? {
        guard let seriesId = shownCard.seriesId else { return nil }
        let name = shownCard.subtitle.components(separatedBy: " · ").first ?? ""
        return Card(id: seriesId, kind: .series, title: name, poster: shownCard.poster)
    }
}
