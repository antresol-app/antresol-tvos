import Foundation
import XCTest
@testable import AntresolKit

/// An anime's own seasons over the series page's episodes («Вид»: «Как в релизах» | «Как в TMDB»):
/// decoding of the server's map, the grouping, the place a page opens on and keeps, and the grouping a title remembers.
final class EpisodeGroupingTests: XCTestCase {
    private let today = "2026-11-14"

    private func decode(_ json: String) throws -> TrackingEpisodes {
        try JSONDecoder().decode(TrackingEpisodes.self, from: Data(json.utf8))
    }

    /// A TMDB episode: aired and on disk (item `season * 100 + number`) unless said otherwise.
    private func episode(_ season: Int, _ number: Int, watched: Bool = false, airDate: String = "2020-01-01", onDisk: Bool = true) -> TrackingEpisode {
        TrackingEpisode(
            season: season, number: number, name: "E\(season).\(number)", airDate: airDate, watched: watched,
            sources: onDisk ? [TrackingSource(kind: "library", meta: TrackingSourceMeta(itemId: season * 100 + number))] : []
        )
    }

    private func guide(_ episodes: [TrackingEpisode], anime: [AnimeSeason]) -> EpisodeGuide {
        EpisodeGuide(library: [], tracking: TrackingEpisodes(title: TrackingTitle(), episodes: episodes, animeSeasons: anime), today: today)
    }

    /// TMDB lists one season of five episodes and a special; the anime counts two seasons.
    private var animeGuide: EpisodeGuide {
        guide(
            [episode(0, 1, onDisk: false)] + (1...5).map { episode(1, $0) },
            anime: [
                AnimeSeason(season: 1, name: "Season 1", episodes: [EpisodeKey(1, 1), EpisodeKey(1, 2)]),
                AnimeSeason(season: 2, name: "Season 2", episodes: [EpisodeKey(1, 3), EpisodeKey(1, 4), EpisodeKey(1, 5)]),
            ]
        )
    }

    private func numbers(_ group: GuideGroup) -> [[Int?]] {
        group.rows.map { [$0.episode.number, $0.number, $0.tmdbNumber] }
    }

    // MARK: Decoding

    func testDecodesTheAnimeSeasons() throws {
        let answer = try decode(#"""
        {"title": {"kind": "series", "tmdbId": 1}, "episodes": [{"season": 1, "number": 49}, {"season": 1, "number": 50}],
         "animeSeasons": [{"season": 3, "name": "Third", "episodes": [[1, 49], [1, 50]]}, {"season": 4, "episodes": []}]}
        """#)
        XCTAssertEqual(answer.animeSeasons, [
            AnimeSeason(season: 3, name: "Third", episodes: [EpisodeKey(1, 49), EpisodeKey(1, 50)]),
            AnimeSeason(season: 4, name: "", episodes: []),
        ])
        XCTAssertEqual(answer.episodes.map(\.number), [49, 50], "the episodes are what they were")
    }

    func testAnswerWithoutTheMapHasNone() throws {
        XCTAssertEqual(try decode(#"{"episodes": [{"season": 1, "number": 1}]}"#).animeSeasons, [])
        let sample = try Samples.decode(TrackingEpisodes.self, "tracking-episodes.json")
        XCTAssertEqual(sample.animeSeasons, [])
        XCTAssertNil(EpisodeGuide(library: [], tracking: sample, today: today).released)
    }

    func testAMistypedMapIsNoMap() throws {
        XCTAssertEqual(try decode(#"{"episodes": [], "animeSeasons": "x"}"#).animeSeasons, [])
        // a season whose list is not pairs holds no episode; the others are read
        let answer = try decode(#"{"episodes": [], "animeSeasons": [{"season": 1, "episodes": [[1]]}, {"season": 2, "episodes": [[1, 2]]}]}"#)
        XCTAssertEqual(answer.animeSeasons.map(\.season), [1, 2])
        XCTAssertEqual(answer.animeSeasons.map(\.episodes), [[], [EpisodeKey(1, 2)]])
    }

    // MARK: Grouping

    func testReleasedSeasonsNumberTheEpisodesInsideTheSeason() throws {
        let guide = animeGuide
        XCTAssertTrue(guide.hasReleasedView)
        let groups = guide.groups(.released)
        // the special, which no season of the anime holds, follows under TMDB's season 0
        XCTAssertEqual(groups.map(\.id), [.anime(1), .anime(2), .tmdb(0)])
        XCTAssertEqual(groups.map(\.isAnime), [true, true, false])
        // [TMDB number, number shown, TMDB's beside it when it differs]
        XCTAssertEqual(numbers(groups[0]), [[1, 1, nil], [2, 2, nil]])
        XCTAssertEqual(numbers(groups[1]), [[3, 1, 3], [4, 2, 4], [5, 3, 5]], "«1 · 3»: the first of the season, TMDB's third")
        XCTAssertEqual(numbers(groups[2]), [[1, 1, nil]])
    }

    func testTheRowsAreTheGuidesOwnEpisodes() throws {
        let guide = animeGuide
        let mine = guide.groups(.released).flatMap(\.rows).map(\.episode)
        let theirs = guide.seasons.flatMap(\.episodes)
        XCTAssertEqual(Set(mine.map(\.id)), Set(theirs.map(\.id)))
        for row in guide.groups(.released).flatMap(\.rows) {
            XCTAssertEqual(row.episode, theirs.first { $0.id == row.episode.id }, "same card, state, mark and name")
        }
    }

    func testTMDBGroupingIsTheGuideAsBefore() throws {
        let guide = animeGuide
        let groups = guide.groups(.tmdb)
        XCTAssertEqual(groups.map(\.id), guide.seasons.map { .tmdb($0.number) })
        XCTAssertEqual(groups.map(\.id), [.tmdb(0), .tmdb(1)])
        XCTAssertEqual(groups[1].rows.map(\.number), [1, 2, 3, 4, 5])
        XCTAssertTrue(groups.flatMap(\.rows).allSatisfy { $0.tmdbNumber == nil })
        XCTAssertFalse(groups.contains(where: \.isAnime))
    }

    func testLeftoversFollowUnderTheirTMDBSeasons() throws {
        let guide = guide(
            [episode(1, 1), episode(1, 2), episode(1, 3), episode(2, 1), episode(3, 1)],
            anime: [AnimeSeason(season: 1, episodes: [EpisodeKey(1, 1), EpisodeKey(1, 2)])]
        )
        let groups = guide.groups(.released)
        XCTAssertEqual(groups.map(\.id), [.anime(1), .tmdb(1), .tmdb(2), .tmdb(3)], "TMDB's season 1 has what the anime lacks, and the anime's number does not clash")
        XCTAssertEqual(groups[1].rows.map(\.episode.number), [3])
        XCTAssertEqual(groups[1].rows.map(\.number), [3], "outside the anime's seasons TMDB's number is the number")
    }

    func testAMissingEpisodeKeepsItsPlaceAndTheLowestSeasonComesFirst() throws {
        let guide = guide(
            [episode(1, 1), episode(1, 3), episode(1, 4), episode(2, 2)],
            anime: [
                AnimeSeason(season: 3, episodes: [EpisodeKey(1, 3), EpisodeKey(1, 99), EpisodeKey(1, 4)]),
                AnimeSeason(season: 1, episodes: [EpisodeKey(1, 1)]),
            ]
        )
        let groups = guide.groups(.released)
        XCTAssertEqual(groups.map(\.id), [.anime(1), .anime(3), .tmdb(2)])
        // the missing one is still the second of the season: the next is the third
        XCTAssertEqual(numbers(groups[1]), [[3, 1, 3], [4, 3, 4]])
        XCTAssertEqual(numbers(groups[0]), [[1, 1, nil]])
    }

    func testAnEpisodeIsInTheFirstSeasonThatNamesIt() throws {
        let guide = guide(
            [episode(1, 1)],
            anime: [AnimeSeason(season: 1, episodes: [EpisodeKey(1, 1)]), AnimeSeason(season: 2, episodes: [EpisodeKey(1, 1)])]
        )
        XCTAssertEqual(guide.groups(.released).map(\.id), [.anime(1)])
    }

    func testAMapThatHoldsNoEpisodeAddsNoView() throws {
        let guide = guide([episode(1, 1), episode(1, 2)], anime: [AnimeSeason(season: 1, episodes: [EpisodeKey(7, 1)]), AnimeSeason(season: 2)])
        XCTAssertFalse(guide.hasReleasedView)
        XCTAssertNil(guide.released)
        XCTAssertEqual(guide.effectiveGrouping(.released), .tmdb)
        XCTAssertEqual(guide.groups(.released), guide.groups(.tmdb), "asked for the released grouping, the guide answers TMDB's")
    }

    func testNoMapLeavesTheGuideAsItWas() throws {
        let plain = guide([episode(1, 1), episode(1, 2), episode(2, 1)], anime: [])
        XCTAssertFalse(plain.hasReleasedView)
        XCTAssertEqual(plain.groups(.released).map(\.id), [.tmdb(1), .tmdb(2)])
        XCTAssertEqual(plain.groups(.released).flatMap(\.rows).map(\.number), [1, 2, 1])
        // the library's own list (no answer at all) has no map either
        let library = try Samples.decode(ItemDetail.self, "item-series.json").seasons
        let fallback = EpisodeGuide(library: library, tracking: nil, today: today)
        XCTAssertFalse(fallback.hasReleasedView)
        XCTAssertEqual(fallback.groups(.tmdb).map(\.libraryId), [3, 11])
    }

    func testATMDBSeasonKeepsItsLibraryTitleAndItem() throws {
        let library = try Samples.decode(ItemDetail.self, "item-series.json").seasons
        // the library's own episode items (4, 5, 12), so the answer names what the library has
        let items = [(1, 1, 4), (1, 2, 5), (2, 1, 12)]
        let answer = TrackingEpisodes(
            title: TrackingTitle(),
            episodes: items.map { season, number, item in
                TrackingEpisode(season: season, number: number, airDate: "2020-01-01", sources: [TrackingSource(kind: "library", meta: TrackingSourceMeta(itemId: item))])
            },
            animeSeasons: [AnimeSeason(season: 1, episodes: [EpisodeKey(1, 1)])]
        )
        let guide = EpisodeGuide(library: library, tracking: answer, today: today)
        let left = try XCTUnwrap(guide.groups(.released).first { $0.id == .tmdb(1) })
        XCTAssertEqual(left.libraryId, guide.seasons[0].libraryId)
        XCTAssertEqual(left.title, guide.seasons[0].title)
        XCTAssertEqual(left.rows.map(\.episode.number), [2])
        XCTAssertEqual(guide.groups(.released).first?.libraryId, nil, "a season of the anime is not a library season")
    }

    // MARK: The season a page opens on

    func testReleasedOpensOnTheFirstSeasonWithSomethingToWatch() throws {
        let watchedFirst = guide(
            [episode(1, 1, watched: true), episode(1, 2, watched: true), episode(1, 3), episode(1, 4), episode(1, 5)],
            anime: [
                AnimeSeason(season: 1, episodes: [EpisodeKey(1, 1), EpisodeKey(1, 2)]),
                AnimeSeason(season: 2, episodes: [EpisodeKey(1, 3), EpisodeKey(1, 4), EpisodeKey(1, 5)]),
            ]
        )
        XCTAssertEqual(watchedFirst.openingGroup(.released, preferredItemId: nil), .anime(2))
        XCTAssertEqual(animeGuide.openingGroup(.released, preferredItemId: nil), .anime(1))
        // a page's TMDB place (its next episode's season) is not an anime season: ignored
        XCTAssertEqual(watchedFirst.openingGroup(.released, preferredItemId: 101), .anime(2))
    }

    func testAnEpisodeStillToAirIsNothingToWatch() throws {
        let guide = guide(
            [episode(1, 1, watched: true), episode(1, 2, airDate: "2026-12-01", onDisk: false), episode(1, 3, airDate: "2026-12-08", onDisk: false)],
            anime: [AnimeSeason(season: 1, episodes: [EpisodeKey(1, 1)]), AnimeSeason(season: 2, episodes: [EpisodeKey(1, 2), EpisodeKey(1, 3)])]
        )
        XCTAssertEqual(guide.openingGroup(.released, preferredItemId: nil), .anime(1), "nothing left to watch anywhere: the first")
    }

    func testTMDBOpensAsItAlwaysDid() throws {
        let guide = animeGuide
        XCTAssertEqual(guide.openingGroup(.tmdb, preferredItemId: nil), .tmdb(1), "the first season with a download, not the specials")
        XCTAssertEqual(guide.openingGroup(.tmdb, preferredItemId: 101), .tmdb(1))
        XCTAssertNil(EpisodeGuide(library: [], tracking: nil, today: "").openingGroup(.tmdb, preferredItemId: nil))
    }

    // MARK: Selection

    func testAPageOpensOnTheReleasedGroupingByDefault() throws {
        let guide = animeGuide
        var selection = GuideSelection()
        selection.refresh(for: guide, preferredItemId: nil)
        XCTAssertEqual(selection.grouping(in: guide), .released)
        XCTAssertEqual(selection.current(in: guide)?.id, .anime(1))
        XCTAssertEqual(selection.groups(in: guide).map(\.id), [.anime(1), .anime(2), .tmdb(0)])
    }

    func testChoosingASeasonSticksThroughARefresh() throws {
        let guide = animeGuide
        var selection = GuideSelection()
        selection.refresh(for: guide, preferredItemId: nil)
        selection.choose(group: .anime(2))
        selection.refresh(for: guide, preferredItemId: nil)
        XCTAssertEqual(selection.current(in: guide)?.id, .anime(2))
    }

    func testSwitchingTheViewKeepsTheSeasonOfTheEpisodeTheProfileWasAt() throws {
        let guide = animeGuide
        var selection = GuideSelection()
        selection.refresh(for: guide, preferredItemId: nil)
        selection.choose(group: .anime(2))
        selection.choose(.tmdb, in: guide)
        XCTAssertEqual(selection.requested, .tmdb)
        XCTAssertEqual(selection.current(in: guide)?.id, .tmdb(1), "episodes 3-5 are in TMDB's season 1")
        XCTAssertEqual(selection.groups(in: guide).map(\.id), [.tmdb(0), .tmdb(1)])
        selection.choose(.released, in: guide)
        XCTAssertEqual(selection.current(in: guide)?.id, .anime(1), "back on the season that holds the first episode of TMDB's season 1")
    }

    func testTheSpecialsStayWhereTheyAre() throws {
        let guide = animeGuide
        var selection = GuideSelection()
        selection.refresh(for: guide, preferredItemId: nil)
        selection.choose(group: .tmdb(0))
        selection.choose(.tmdb, in: guide)
        XCTAssertEqual(selection.current(in: guide)?.id, .tmdb(0))
        selection.choose(.released, in: guide)
        XCTAssertEqual(selection.current(in: guide)?.id, .tmdb(0))
    }

    func testTMDBGroupingOpensOnTheSeasonThePageSaid() throws {
        let guide = animeGuide
        var selection = GuideSelection(requested: .tmdb)
        selection.refresh(for: guide, preferredItemId: 105)
        XCTAssertEqual(selection.current(in: guide)?.id, .tmdb(1))
    }

    func testAGuideWithoutAMapIgnoresTheRequestedGrouping() throws {
        let plain = guide([episode(1, 1), episode(2, 1)], anime: [])
        var selection = GuideSelection(requested: .released)
        selection.refresh(for: plain, preferredItemId: nil)
        XCTAssertEqual(selection.grouping(in: plain), .tmdb)
        XCTAssertEqual(selection.current(in: plain)?.id, .tmdb(1))
        selection.choose(.tmdb, in: plain)
        XCTAssertEqual(selection.current(in: plain)?.id, .tmdb(1))
    }

    func testTheMapArrivingAfterTheLibrarysListStartsOverInTheReleasedSeasons() throws {
        // a page shows the library's list at once, and the full answer (with the map) replaces it
        let library = try Samples.decode(ItemDetail.self, "item-series.json").seasons
        let first = EpisodeGuide(library: library, tracking: nil, today: today)
        var selection = GuideSelection()
        selection.refresh(for: first, preferredItemId: nil)
        XCTAssertEqual(selection.current(in: first)?.id, .tmdb(1))
        let full = EpisodeGuide(
            library: [],
            tracking: TrackingEpisodes(
                title: TrackingTitle(), episodes: [episode(1, 1), episode(1, 2), episode(2, 1)],
                animeSeasons: [AnimeSeason(season: 1, episodes: [EpisodeKey(1, 1)]), AnimeSeason(season: 2, episodes: [EpisodeKey(1, 2), EpisodeKey(2, 1)])]
            ),
            today: today
        )
        selection.refresh(for: full, preferredItemId: nil)
        XCTAssertEqual(selection.grouping(in: full), .released)
        XCTAssertEqual(selection.current(in: full)?.id, .anime(1), "not TMDB's season 1 picked before the map came")
    }

    func testAChosenTMDBViewSurvivesTheGuidesRefresh() throws {
        let guide = animeGuide
        var selection = GuideSelection()
        selection.refresh(for: guide, preferredItemId: nil)
        selection.choose(.tmdb, in: guide)
        selection.choose(group: .tmdb(0))
        selection.refresh(for: guide, preferredItemId: nil)
        XCTAssertEqual(selection.grouping(in: guide), .tmdb)
        XCTAssertEqual(selection.current(in: guide)?.id, .tmdb(0))
    }

    func testAPickedSeasonThatLeftTheGuideFallsBackToTheOpeningOne() throws {
        var selection = GuideSelection()
        selection.refresh(for: animeGuide, preferredItemId: nil)
        selection.choose(group: .anime(2))
        let smaller = guide([episode(1, 1)], anime: [AnimeSeason(season: 1, episodes: [EpisodeKey(1, 1)])])
        selection.refresh(for: smaller, preferredItemId: nil)
        XCTAssertEqual(selection.current(in: smaller)?.id, .anime(1))
    }

    // MARK: Memory

    func testTheGroupingIsRememberedPerTitle() throws {
        let suite = "EpisodeGroupingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = EpisodeGroupingMemory(defaults: defaults)
        XCTAssertEqual(memory.grouping(kind: "series", tmdbId: 5), .released, "the default")
        memory.set(.tmdb, kind: "series", tmdbId: 5)
        XCTAssertEqual(memory.grouping(kind: "series", tmdbId: 5), .tmdb)
        XCTAssertEqual(EpisodeGroupingMemory(defaults: defaults).grouping(kind: "series", tmdbId: 5), .tmdb, "kept on the device")
        XCTAssertEqual(memory.grouping(kind: "series", tmdbId: 6), .released, "another title has its own")
        XCTAssertEqual(memory.grouping(kind: "movie", tmdbId: 5), .released, "and another kind")
        memory.set(.released, kind: "series", tmdbId: 5)
        XCTAssertEqual(memory.grouping(kind: "series", tmdbId: 5), .released)
        defaults.set("anything else", forKey: "antresol.episodeView.series.7")
        XCTAssertEqual(memory.grouping(kind: "series", tmdbId: 7), .released)
    }
}
