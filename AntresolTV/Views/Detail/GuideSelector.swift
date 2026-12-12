import AntresolKit
import Observation
import SwiftUI

/// Which grouping a series page shows and which of its seasons is open: what the library page
/// (`VideoDetailModel`) and the page of a title off the library (`TitleDetailModel`) share. The
/// grouping chosen for a title is remembered on this device (`EpisodeGroupingMemory`).
@MainActor
@Observable
final class GuidePlace {
    private(set) var selection = GuideSelection()
    @ObservationIgnored private let memory: EpisodeGroupingMemory
    /// The title whose remembered grouping `selection` took.
    @ObservationIgnored private var rememberedFor: Int?

    init(memory: EpisodeGroupingMemory = EpisodeGroupingMemory()) {
        self.memory = memory
    }

    /// The open season of `guide`.
    func current(in guide: EpisodeGuide) -> GuideGroup? {
        selection.current(in: guide)
    }

    /// The guide was built (again) for the show `tmdbId`: the open season stays, else one opens
    /// (`preferredItemId`: the page's own place, which only TMDB's grouping follows).
    func update(_ guide: EpisodeGuide, tmdbId: Int?, preferredItemId: Int?) {
        if let tmdbId, rememberedFor != tmdbId {
            rememberedFor = tmdbId
            selection.requested = memory.grouping(kind: "series", tmdbId: tmdbId)
        }
        selection.refresh(for: guide, preferredItemId: preferredItemId)
    }

    /// «View»: the other grouping, on the season of the episode the page was at; remembered for the show.
    func choose(_ grouping: EpisodeGrouping, in guide: EpisodeGuide, tmdbId: Int?) {
        selection.choose(grouping, in: guide)
        if let tmdbId { memory.set(grouping, kind: "series", tmdbId: tmdbId) }
    }

    func choose(group: GuideGroup.ID) {
        selection.choose(group: group)
    }
}

/// What a series page puts above its row of episodes: for an anime, the «View» pill (its own
/// seasons, or TMDB's), then the season pill (a single season is named instead) with the count of
/// its episodes. Both pills are the same segmented control: reached with the remote, Select picks.
struct GuideSelector: View {
    let guide: EpisodeGuide
    let place: GuidePlace
    let current: GuideGroup
    /// The show's TMDB id, to remember the grouping for.
    let tmdbId: Int?

    var body: some View {
        let grouping = place.selection.grouping(in: guide)
        let groups = place.selection.groups(in: guide)
        VStack(alignment: .leading, spacing: 4) {
            if guide.hasReleasedView {
                SegmentedPill(
                    options: [
                        SegmentedPill<EpisodeGrouping>.Option(value: .released, title: String(localized: "As Released", bundle: .localized)),
                        SegmentedPill<EpisodeGrouping>.Option(value: .tmdb, title: String(localized: "As on TMDB", bundle: .localized)),
                    ],
                    selection: Binding(get: { grouping }, set: { place.choose($0, in: guide, tmdbId: tmdbId) }),
                    label: String(localized: "View", bundle: .localized)
                )
                .padding(.vertical, 12)
                .padding(.horizontal, Theme.Layout.margin)
            }
            HStack(spacing: 28) {
                if groups.count > 1 {
                    let pill = SegmentedPill(
                        options: groups.map { SegmentedPill<GuideGroup.ID>.Option(value: $0.id, title: Self.title(of: $0, in: grouping)) },
                        selection: Binding(get: { current.id }, set: { place.choose(group: $0) })
                    )
                    .padding(.vertical, 12)
                    // Many seasons scroll within the row (to the focused pill) instead
                    // of running off the screen.
                    ViewThatFits(in: .horizontal) {
                        pill
                        ScrollView(.horizontal, showsIndicators: false) { pill }
                            .scrollClipDisabled()
                    }
                } else {
                    Text(verbatim: Self.title(of: current, in: grouping))
                        .font(Theme.Typography.sectionTitle)
                        .foregroundStyle(Theme.Colors.label)
                }
                Text(verbatim: String(localized: "\(current.rows.count) episodes", bundle: .localized))
                    .font(Theme.Typography.meta)
                    .foregroundStyle(Theme.Colors.label3)
                    .fixedSize()
            }
            .padding(.horizontal, Theme.Layout.margin)
        }
    }

    /// A season of the anime is «Season N»; what lies outside them, in TMDB's season N, says so (the specials
    /// keep their name).
    static func title(of group: GuideGroup, in grouping: EpisodeGrouping) -> String {
        if group.isAnime { return String(localized: "Season \(group.number)", bundle: .localized) }
        if grouping == .released, group.number > 0 { return String(localized: "Season \(group.number) on TMDB", bundle: .localized) }
        if !group.title.isEmpty { return group.title }
        if group.number == 0 { return String(localized: "Specials", bundle: .localized) }
        return String(localized: "Season \(group.number)", bundle: .localized)
    }
}
