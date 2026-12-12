import Foundation

/// How a series page groups its episodes into seasons. TMDB lists an anime as one long season
/// while its releases count several: the server then sends the anime's own seasons over the same
/// episodes (`TrackingEpisodes.animeSeasons`), and the page offers both groupings. The rows are
/// always the episodes of the guide; only their grouping and the number shown first change.
public enum EpisodeGrouping: String, Hashable, Sendable, CaseIterable {
    /// «Как в релизах»: the anime's own seasons, each episode numbered inside its season. The default.
    case released
    /// «Как в TMDB»: the guide's own seasons.
    case tmdb
}

/// One episode of a group, with the numbers it is shown by.
public struct GuideRow: Hashable, Identifiable, Sendable {
    public var episode: GuideEpisode
    /// The number shown first: TMDB's in TMDB's grouping, the one inside the anime's season otherwise.
    public var number: Int
    /// TMDB's own number, shown small beside `number` when the two differ (the released grouping only).
    public var tmdbNumber: Int?

    public var id: String { episode.id }

    public init(episode: GuideEpisode, number: Int, tmdbNumber: Int? = nil) {
        self.episode = episode
        self.number = number
        self.tmdbNumber = tmdbNumber
    }
}

/// A season of a grouping: one of the anime's, or one of TMDB's (every season of TMDB's grouping,
/// and what no season of the anime holds in the released one).
public struct GuideGroup: Hashable, Identifiable, Sendable {
    /// A season of the anime and one of TMDB's may have the same number: the kind tells them apart.
    public enum ID: Hashable, Sendable {
        case anime(Int)
        case tmdb(Int)
    }

    public var id: ID
    public var number: Int
    /// The library's title of a TMDB season, `""` for the anime's and for one the library lacks.
    public var title: String
    /// The library season item of a TMDB season, if any.
    public var libraryId: Int?
    public var rows: [GuideRow]

    public var isAnime: Bool {
        if case .anime = id { return true }
        return false
    }

    public init(id: ID, number: Int, title: String = "", libraryId: Int? = nil, rows: [GuideRow]) {
        self.id = id
        self.number = number
        self.title = title
        self.libraryId = libraryId
        self.rows = rows
    }

    /// A season of the guide (or the `episodes` of it that are left), its episodes numbered as TMDB has them.
    init(_ season: GuideSeason, episodes: [GuideEpisode]? = nil) {
        self.init(
            id: .tmdb(season.number), number: season.number, title: season.title, libraryId: season.libraryId,
            rows: (episodes ?? season.episodes).map { GuideRow(episode: $0, number: $0.number) }
        )
    }

    /// The guide's episodes by the anime's seasons, each row numbered by its place in the season;
    /// the episodes of none of them (specials, what the series' list lacks yet) follow, under their
    /// TMDB seasons. A season of the anime with no episode of the guide is left out, a missing
    /// episode keeps its place (the next one is still the third), and an episode named twice stays
    /// in the first season that names it. nil when no episode lies in a season of the anime: there
    /// is no second grouping then.
    static func released(seasons: [GuideSeason], anime: [AnimeSeason]) -> [GuideGroup]? {
        guard !anime.isEmpty else { return nil }
        var byKey: [EpisodeKey: GuideEpisode] = [:]
        for episode in seasons.flatMap(\.episodes) where byKey[EpisodeKey(episode.season, episode.number)] == nil {
            byKey[EpisodeKey(episode.season, episode.number)] = episode
        }
        var used = Set<String>()
        var groups: [GuideGroup] = []
        // stable: two entries of one season keep the order they were sent in
        for entry in anime.enumerated().sorted(by: { ($0.element.season, $0.offset) < ($1.element.season, $1.offset) }).map(\.element) {
            var rows: [GuideRow] = []
            for (index, key) in entry.episodes.enumerated() {
                guard let episode = byKey[key], used.insert(episode.id).inserted else { continue }
                let place = index + 1
                rows.append(GuideRow(episode: episode, number: place, tmdbNumber: episode.number == place ? nil : episode.number))
            }
            if !rows.isEmpty { groups.append(GuideGroup(id: .anime(entry.season), number: entry.season, rows: rows)) }
        }
        guard !groups.isEmpty else { return nil }
        for season in seasons {
            let rest = season.episodes.filter { !used.contains($0.id) }
            if !rest.isEmpty { groups.append(GuideGroup(season, episodes: rest)) }
        }
        return groups
    }
}

extension EpisodeGuide {
    /// The released grouping exists: some episode lies in a season of the anime.
    public var hasReleasedView: Bool { released != nil }

    /// What `requested` comes to here: the released grouping only when the guide has one.
    public func effectiveGrouping(_ requested: EpisodeGrouping) -> EpisodeGrouping {
        requested == .released && released != nil ? .released : .tmdb
    }

    /// The seasons of a grouping (TMDB's when the guide has no released one).
    public func groups(_ grouping: EpisodeGrouping) -> [GuideGroup] {
        if grouping == .released, let released { return released }
        return seasons.map { GuideGroup($0) }
    }

    /// The season a page opens on. TMDB's grouping: the one holding `preferredItemId` (a season or
    /// episode item), else the first with a downloaded episode (`initialSeason`). The released one
    /// ignores TMDB's numbers: the first season with something left to watch (an episode neither
    /// watched nor still to air), else the first.
    public func openingGroup(_ grouping: EpisodeGrouping, preferredItemId: Int?) -> GuideGroup.ID? {
        let groups = groups(grouping)
        if grouping == .released, released != nil {
            let open = groups.first { $0.rows.contains { !$0.episode.watched && $0.episode.state != .upcoming } }
            return (open ?? groups.first)?.id
        }
        return initialSeason(preferredItemId: preferredItemId).map { .tmdb($0) } ?? groups.first?.id
    }
}

/// Which grouping a page shows and which of its seasons is open: the state the two series pages share.
public struct GuideSelection: Equatable, Sendable {
    /// The grouping the profile chose (or the remembered one). It only applies to a guide that has a released grouping.
    public var requested: EpisodeGrouping
    public private(set) var group: GuideGroup.ID?
    /// The grouping `group` was picked in: a guide that gets its map after the library's list shows
    /// the other one, and the place picked in the first is not carried over.
    private var pickedIn: EpisodeGrouping?

    public init(requested: EpisodeGrouping = .released) {
        self.requested = requested
    }

    public func grouping(in guide: EpisodeGuide) -> EpisodeGrouping {
        guide.effectiveGrouping(requested)
    }

    public func groups(in guide: EpisodeGuide) -> [GuideGroup] {
        guide.groups(grouping(in: guide))
    }

    /// The open season; the first when none is picked or the pick is not in the guide.
    public func current(in guide: EpisodeGuide) -> GuideGroup? {
        let groups = groups(in: guide)
        return groups.first { $0.id == group } ?? groups.first
    }

    /// The guide was built (again): the open season stays, else the grouping's opening one opens.
    public mutating func refresh(for guide: EpisodeGuide, preferredItemId: Int?) {
        let grouping = grouping(in: guide)
        if pickedIn == grouping, groups(in: guide).contains(where: { $0.id == group }) { return }
        group = guide.openingGroup(grouping, preferredItemId: preferredItemId)
        pickedIn = grouping
    }

    /// «Вид»: the place stays on the season that holds the episode the open season began with.
    public mutating func choose(_ grouping: EpisodeGrouping, in guide: EpisodeGuide) {
        let here = current(in: guide)?.rows.first?.episode.id
        requested = grouping
        let now = self.grouping(in: guide)
        let next = guide.groups(now)
        group = here.flatMap { id in next.first { $0.rows.contains { $0.episode.id == id } }?.id }
            ?? guide.openingGroup(now, preferredItemId: nil)
        pickedIn = now
    }

    public mutating func choose(group id: GuideGroup.ID) {
        group = id
    }
}

/// The grouping chosen for a title, remembered on this device per kind and TMDB id (`antresol.episodeView.<kind>.<id>`,
/// the web's key): «Как в релизах» until the profile picks the other.
/// `@unchecked`: `UserDefaults` is thread-safe but not marked `Sendable` (as `TVProfileMemory`).
public final class EpisodeGroupingMemory: @unchecked Sendable {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private static func key(_ kind: String, _ tmdbId: Int) -> String { "antresol.episodeView.\(kind).\(tmdbId)" }

    public func grouping(kind: String, tmdbId: Int) -> EpisodeGrouping {
        defaults.string(forKey: Self.key(kind, tmdbId)) == EpisodeGrouping.tmdb.rawValue ? .tmdb : .released
    }

    public func set(_ grouping: EpisodeGrouping, kind: String, tmdbId: Int) {
        defaults.set(grouping.rawValue, forKey: Self.key(kind, tmdbId))
    }
}
