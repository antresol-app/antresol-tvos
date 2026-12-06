import AntresolKit
import Foundation
import Observation

/// Loads a movie, series, season or episode page and performs its actions (watchlist,
/// watched state). Season cards open their series with that season selected.
@MainActor
@Observable
final class VideoDetailModel {
    enum State {
        case loading
        case loaded(ItemDetail)
        case failed(String)
    }

    /// The card the page was opened with; shown while the detail loads.
    let card: Card
    private(set) var state: State = .loading
    /// Saved position of a movie or episode (`GET /api/progress`).
    private(set) var progress: PlaybackProgress?
    /// A series' place (`GET /api/progress` of the series): for a Family member, whose watching it is and its own
    /// mark («Вернуться к своей отметке»).
    private(set) var seriesPlace: PlaybackProgress?
    /// A series' full episode list (`/api/tracking/.../episodes`), nil when the server
    /// has none for it (older than 0.5.0, the title hidden by the age filter, an error).
    private(set) var tracking: TrackingEpisodes?
    /// The seasons and episodes of a series page: every episode when the server has the
    /// full list, the library's otherwise.
    private(set) var guide: EpisodeGuide?
    /// The season number shown on a series page.
    var selectedSeasonNumber: Int?
    /// The season item the page was opened with, chosen once the seasons are known.
    private var openedSeasonId: Int?
    /// The movie's or series' trailers (`/api/items/{id}/trailers`), empty until loaded or
    /// when there are none.
    private(set) var trailers: [Trailer] = []
    @ObservationIgnored private var trailersLoaded = false
    /// The other profiles' places in this title (`GET /api/items/{id}/family`): empty for a kid,
    /// an older server, an error, and when nobody else has progress.
    private(set) var family: [FamilyMember] = []
    /// Actions in flight, so their buttons can be disabled.
    private(set) var busy: Set<Action> = []
    /// The last action error, shown under the buttons.
    private(set) var actionError: String?

    enum Action: Hashable {
        case watchlist
        case watched(Int)
        case ownMark
    }

    init(card: Card) {
        self.card = card
        if card.kind == .season {
            openedSeasonId = card.id
        }
    }

    /// The id the page loads: a season opens its series.
    private var itemId: Int {
        card.kind == .season ? (card.seriesId ?? card.id) : card.id
    }

    var detail: ItemDetail? {
        if case .loaded(let detail) = state { return detail }
        return nil
    }

    var selectedSeason: GuideSeason? {
        guard let guide else { return nil }
        return guide.seasons.first { $0.number == selectedSeasonNumber } ?? guide.seasons.first
    }

    /// Whether a movie or episode has a saved position to resume from.
    var canResume: Bool {
        ResumePolicy.videoStartSec(progress) > 0
    }

    /// Whether a movie or episode is marked finished.
    var isWatched: Bool {
        progress?.finished ?? false
    }

    /// Whether every episode of a series is watched.
    var isSeriesWatched: Bool {
        guard let detail else { return false }
        let episodes = detail.seasons.flatMap(\.episodes)
        return !episodes.isEmpty && episodes.allSatisfy(\.watched)
    }

    /// Loads (or refreshes in place, keeping the page on screen) the detail and progress.
    func load(using appState: AppState) async {
        guard let client = appState.client else { return }
        if case .failed = state { state = .loading }
        do {
            // A movie's or episode's position is asked for beside the item, not after it.
            let asksEarly = card.kind == .movie || card.kind == .episode
            async let early: PlaybackProgress? = asksEarly ? try? await client.progress(itemId: itemId) : nil
            let detail = try await client.item(id: itemId)
            if detail.kind == .movie || detail.kind == .episode {
                // A failed request keeps the last known position (Resume stays on a
                // refresh); "no progress" is a successful, empty answer.
                let fresh = asksEarly && detail.id == itemId ? await early : try? await client.progress(itemId: detail.id)
                if let fresh { progress = fresh }
            }
            state = .loaded(detail)
            guard detail.kind == .series else {
                guide = nil
                return
            }
            // A failed request keeps what was shown.
            if let place = try? await client.progress(itemId: detail.id), self.detail?.id == detail.id { seriesPlace = place }
            // The library's seasons show at once (with the last full list on a refresh);
            // the full list replaces them when the server has one. Any failure (404/405
            // from servers before 0.5.0, a title the age filter hides) keeps the library's.
            updateGuide(detail)
            if let tmdbId = detail.tmdbId {
                let full = try? await client.trackingEpisodes(kind: .series, tmdbId: tmdbId)
                guard !Task.isCancelled, self.detail?.id == detail.id else { return }
                tracking = full
                updateGuide(detail)
            }
        } catch {
            guard !Task.isCancelled else { return }
            let message = appState.message(for: error)
            if detail == nil, let message { state = .failed(message) }
        }
    }

    // MARK: The own mark

    /// A Family member's own mark here, to go back to: the movie's or episode's, or the series' (the episode it was
    /// left at). nil for anyone else and while the page loads.
    var ownMark: OwnMarkReturn? {
        guard let detail else { return nil }
        switch detail.kind {
        case .movie, .episode: return OwnMarkReturn.library(progress, itemId: detail.id, seriesId: detail.seriesId)
        case .series: return OwnMarkReturn.library(seriesPlace, itemId: detail.id, seriesId: detail.id)
        default: return nil
        }
    }

    /// The Family whose watching this profile's place here comes from, when it is known.
    var viaFamily: String? {
        (detail?.kind == .series ? seriesPlace : progress)?.viaFamily?.name
    }

    /// «Вернуться к своей отметке»: the library's rows go back to the own mark, and so do those of `addons` (the ways
    /// that play this title, whose histories a Family wrote too). Answers what plays now; nil when it failed (the
    /// page shows why) or another press is under way.
    func returnToOwnMark(addons: [String], using appState: AppState) async -> OwnMarkStart? {
        guard var back = ownMark, let client = appState.client, !busy.contains(.ownMark) else { return nil }
        busy.insert(.ownMark)
        actionError = nil
        defer { busy.remove(.ownMark) }
        if let target = wayTarget {
            back.target = target
            back.addons = addons
        }
        do {
            let start = try await client.returnToOwnMark(back)
            await load(using: appState)
            return start
        } catch {
            actionError = appState.message(for: error)
            return nil
        }
    }

    /// Once per page, for a movie or series (a season page is its series'), beside the
    /// detail load. Any failure (a server without the endpoint) means no trailers.
    func loadTrailers(using appState: AppState) async {
        guard !trailersLoaded, [.movie, .series, .season].contains(card.kind), let client = appState.client else { return }
        let list = (try? await client.trailers(itemId: itemId)) ?? []
        guard !Task.isCancelled else { return }
        trailersLoaded = true
        // The best few, as the web's menu lists them.
        trailers = Array(list.prefix(TrailerList.maxOffered))
    }

    /// «Family»: asked for beside the detail, never holding the page up. A kid is not asked (the
    /// server lists nobody for a kid); a failed refresh keeps what was shown.
    func loadFamily(using appState: AppState) async {
        guard let client = appState.client, appState.currentUser?.isKid != true, FamilyKind(card.kind) != nil else { return }
        guard let members = try? await client.family(itemId: itemId), !Task.isCancelled else { return }
        family = members
    }

    /// What the addons' ways are called for on this page: the movie or series, by its TMDB id.
    /// Nil on an episode's page, or for a title without a TMDB id.
    var wayTarget: WayTarget? {
        guard let detail, let tmdbId = detail.tmdbId, tmdbId > 0 else { return nil }
        switch detail.kind {
        case .movie: return WayTarget(kind: "movie", tmdbId: tmdbId, inLibrary: true)
        case .series: return WayTarget(kind: "series", tmdbId: tmdbId, inLibrary: true)
        default: return nil
        }
    }

    private func updateGuide(_ detail: ItemDetail) {
        let guide = EpisodeGuide(library: detail.seasons, tracking: tracking, today: EpisodeGuide.day(Date()))
        self.guide = guide
        if !guide.seasons.contains(where: { $0.number == selectedSeasonNumber }) {
            selectedSeasonNumber = guide.initialSeason(preferredItemId: openedSeasonId ?? detail.next?.id)
        }
        openedSeasonId = nil
    }

    func toggleWatchlist(using appState: AppState) async {
        guard let detail, let client = appState.client else { return }
        await perform(.watchlist, appState: appState) {
            try await client.setInWatchlist(itemId: detail.id, !detail.inWatchlist)
        }
        appState.libraryChanged()
    }

    /// Marks a movie, episode, season or the whole series watched or unwatched.
    func setWatched(itemId: Int, _ watched: Bool, using appState: AppState) async {
        guard let client = appState.client else { return }
        await perform(.watched(itemId), appState: appState) {
            try await client.setWatched(itemId: itemId, watched)
        }
        // Grids and shelves redraw their watched marks.
        appState.libraryChanged()
    }

    private func perform(_ action: Action, appState: AppState, _ work: () async throws -> Void) async {
        guard !busy.contains(action) else { return }
        busy.insert(action)
        actionError = nil
        defer { busy.remove(action) }
        do {
            try await work()
            await load(using: appState)
        } catch {
            actionError = appState.message(for: error)
        }
    }
}
