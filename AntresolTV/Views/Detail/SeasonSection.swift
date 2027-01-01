import AntresolKit
import SwiftUI

/// Seasons of a series: the season pill (for an anime, over it the «View» pill: its own seasons or
/// TMDB's) and a row of episode cards. Clicking a downloaded
/// episode opens its page; the long-press menu plays it or toggles its watched state.
/// When the server has the series' full episode list, episodes not in the library show
/// marked and dimmed (clicking one says so) unless an addon's way plays them (then clicking
/// plays, and they are as bright as library ones), and those still to air greyed with their date.
struct SeasonSection: View {
    let model: VideoDetailModel

    @Environment(AppState.self) private var appState
    @Environment(PlaybackCoordinator.self) private var playback
    @Environment(AddonWays.self) private var addons

    var body: some View {
        if let guide = model.guide, let group = model.place.current(in: guide) {
            VStack(alignment: .leading, spacing: 28) {
                GuideSelector(guide: guide, place: model.place, current: group, tmdbId: model.detail?.tmdbId)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: Theme.Layout.cardSpacing) {
                        ForEach(group.rows) { row in
                            cell(for: row, marked: guide.marksDownloads)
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

    @ViewBuilder
    private func cell(for row: GuideRow, marked: Bool) -> some View {
        let episode = row.episode
        if let card = episode.card {
            NavigationLink(value: Route.item(card.card)) {
                EpisodeCardView(episode: card, state: marked ? .downloaded : nil, isNew: episode.isNew, numbered: row)
                    .withFamily(model.family.filter { $0.itemId == card.id && !$0.finished })
                    .wayBusy(wayTarget(for: episode, inLibrary: true).map { addons.isRunning(for: $0) } ?? false)
            }
            .buttonStyle(CardButtonStyle())
            .playsOnPlayPause(card.card)
            .contextMenu {
                menu(for: card)
                wayItems(for: episode, inLibrary: true)
            }
        } else {
            // Not in the library: focusable, so the row scrolls to it. An addon's way plays it
            // (the one chosen for the show, else the first, as Play would); without one nothing plays.
            Button {
                if let target = wayTarget(for: episode, inLibrary: false),
                   let way = addons.menu(for: target)?.defaultWay {
                    addons.start(WayLaunch(way: way, target: target, card: wayCard(for: episode)), choose: false, appState: appState, playback: playback)
                } else if episode.state == .missing {
                    appState.showNotice(String(localized: "Not in the library", bundle: .localized))
                }
            } label: {
                EpisodeCardView(guide: episode, playable: wayTarget(for: episode, inLibrary: false).map { addons.menu(for: $0) != nil } ?? false, numbered: row, marked: marked)
                    .wayBusy(wayTarget(for: episode, inLibrary: false).map { addons.isRunning(for: $0) } ?? false)
            }
            .buttonStyle(CardButtonStyle())
            .contextMenu { wayItems(for: episode, inLibrary: false) }
        }
    }

    /// The addons' ways for one episode: an episode still to air has none.
    private func wayTarget(for episode: GuideEpisode, inLibrary: Bool) -> WayTarget? {
        guard episode.state != .upcoming else { return nil }
        return model.wayTarget?.episode(season: episode.season, episode: episode.number, inLibrary: inLibrary)
    }

    /// The series' card with the episode's code as its context line.
    private func wayCard(for episode: GuideEpisode) -> Card {
        var card = model.detail?.card ?? model.card
        card.subtitle = String(localized: "S\(episode.season), E\(episode.number)", bundle: .localized)
        return card
    }

    @ViewBuilder
    private func wayItems(for episode: GuideEpisode, inLibrary: Bool) -> some View {
        if let target = wayTarget(for: episode, inLibrary: inLibrary) {
            EpisodeWayMenu(target: target, card: wayCard(for: episode), afterLibrary: inLibrary)
        }
    }

    @ViewBuilder
    private func menu(for episode: EpisodeCard) -> some View {
        Button {
            playback.play(episode.card, from: .resume)
        } label: {
            Label(episode.progress > 0 ? LocalizedStringKey("Resume") : LocalizedStringKey("Play"), systemImage: "play.fill")
        }
        if episode.progress > 0 {
            Button {
                playback.play(episode.card, from: .beginning)
            } label: {
                Label("Play from Beginning", systemImage: "arrow.counterclockwise")
            }
        }
        Button {
            Task { await model.setWatched(itemId: episode.id, !episode.watched, using: appState) }
        } label: {
            Label(
                episode.watched ? LocalizedStringKey("Mark as Unwatched") : LocalizedStringKey("Mark as Watched"),
                systemImage: episode.watched ? "circle" : "checkmark.circle"
            )
        }
    }
}

/// A 16:9 episode card: its own still with progress, or dimmed with the watched eye, then "E2 · 20 min",
/// the title and two lines of overview. On a full episode list the meta line carries
/// "Downloaded", "Not downloaded" or "Airs 1 Dec", and the last two are dimmed (a not downloaded
/// episode an addon's way plays is not: it has a Play like a library one).
struct EpisodeCardView: View {
    let title: String
    let artwork: [String]
    let episodeNo: Int
    /// TMDB's own number, small beside `episodeNo` (an anime shown by its own seasons, where they differ).
    let tmdbNo: Int?
    let durationMs: Int?
    let overview: String?
    let progress: Double
    let watched: Bool
    /// News not watched yet: the «New» badge before the state's mark.
    let isNew: Bool
    /// nil on the library's own list: no mark.
    let state: GuideEpisode.State?
    /// The air date of an upcoming episode.
    let airDay: Date?
    /// An addon's way plays this episode (it is not in the library): it is not dimmed.
    let playable: Bool
    /// «Not downloaded» is said (`EpisodeGuide.marksDownloads`).
    var marked = true
    var width: CGFloat = Theme.Layout.episodeWidth
    /// The other profiles who are in this episode (small faces on its tile).
    var family: [FamilyMember] = []

    @Environment(\.isCardFocused) private var isFocused
    @Environment(\.locale) private var locale

    /// A library episode; `numbered` is the number the page shows it by, when it is not the episode's own.
    init(episode: EpisodeCard, state: GuideEpisode.State? = nil, isNew: Bool = false, numbered: GuideRow? = nil, width: CGFloat = Theme.Layout.episodeWidth) {
        title = episode.title
        // The episode's own still: the backdrop and poster are the series' for every episode.
        artwork = episode.card.wideArtwork
        episodeNo = numbered?.number ?? episode.episodeNo
        tmdbNo = numbered?.tmdbNumber
        durationMs = episode.durationMs
        overview = episode.overview
        progress = episode.progress
        watched = episode.watched
        self.isNew = isNew
        self.state = state
        airDay = nil
        playable = false
        self.width = width
    }

    /// An episode not in the library; `playable`: an addon's way plays it. `numbered`: see above.
    init(guide episode: GuideEpisode, playable: Bool = false, numbered: GuideRow? = nil, marked: Bool = true, width: CGFloat = Theme.Layout.episodeWidth) {
        let number = numbered?.number ?? episode.number
        title = episode.name.isEmpty ? String(localized: "E\(number)", bundle: .localized) : episode.name
        artwork = []
        episodeNo = number
        tmdbNo = numbered?.tmdbNumber
        durationMs = nil
        overview = nil
        progress = 0
        watched = episode.watched
        isNew = episode.isNew
        state = episode.state
        airDay = episode.airDay()
        self.playable = playable
        self.marked = marked
        self.width = width
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardArtwork(
                title: title,
                paths: artwork,
                maxPixelSize: width * 2,
                placeholderAlignment: .topLeading
            )
            .overlay {
                if progress > 0, !watched {
                    ZStack(alignment: .bottom) {
                        Theme.Gradients.scrim
                        ProgressCapsule(value: progress)
                            .padding(.horizontal, 18)
                            .padding(.bottom, 16)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                }
            }
            .frame(width: width, height: width * 9 / 16)
            .overlay(alignment: .topTrailing) { FamilyFaces(members: family) }
            .watchedDimming(watched, width: width, isFocused: isFocused)
            // Only the picture: the lines under it (the air date among them) stay as readable as any.
            .opacity(dimming)
            .cardLift(isFocused: isFocused)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    codeText
                    if isNew {
                        AccentBadge(text: String(localized: "New", bundle: .localized))
                    }
                    if let mark {
                        BadgeRow(badges: [mark])
                    }
                }
                Text(verbatim: title)
                    .font(Theme.Typography.cardTitle)
                    .foregroundStyle(Theme.Colors.label)
                    .lineLimit(1)
                    // read first, as the card is named by it
                    .accessibilitySortPriority(1)
                if let overview, !overview.isEmpty {
                    Text(verbatim: overview)
                        .font(Theme.Typography.cardMeta)
                        .foregroundStyle(Theme.Colors.label3)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(.top, 20)
            .offset(y: isFocused ? 12 : 0)
        }
        .frame(width: width, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(verbatim: family.map(\.name).joined(separator: ", ")))
    }

    /// The same tile with the family's faces on it.
    func withFamily(_ members: [FamilyMember]) -> EpisodeCardView {
        var copy = self
        copy.family = members
        return copy
    }

    /// The picture of an episode that is not downloaded is dimmer than one that is (unless a way plays it);
    /// one still to air is greyed further. Focus lifts both a little.
    private var dimming: Double {
        state?.opacity(isFocused: isFocused, playable: playable) ?? 1
    }

    /// "Downloaded", "Not downloaded", "Airs 1 Dec". Beside the duration there is room for one chip, so a
    /// downloaded episode that is new says only that.
    private var mark: String? {
        switch state {
        case .downloaded: return isNew ? nil : String(localized: "Downloaded", bundle: .localized)
        case .missing: return marked ? String(localized: "Not downloaded", bundle: .localized) : nil
        case .upcoming:
            guard let airDay else { return String(localized: "Upcoming", bundle: .localized) }
            let sameYear = Calendar.current.component(.year, from: airDay) == Calendar.current.component(.year, from: Date())
            let style = sameYear
                ? Date.FormatStyle(date: .omitted, time: .omitted).day().month(.abbreviated)
                : Date.FormatStyle(date: .omitted, time: .omitted).day().month(.abbreviated).year()
            return String(localized: "Airs \(airDay.formatted(style.locale(locale)))", bundle: .localized)
        case nil: return nil
        }
    }

    /// "E2 · 20 min", with TMDB's number small and secondary after the first ("E5 · 53 · 20 min").
    private var codeText: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: String(localized: "E\(episodeNo)", bundle: .localized))
                .font(Theme.Typography.cardMeta)
                .foregroundStyle(Theme.Colors.label2)
            if let tmdbNo {
                Text(verbatim: "· \(tmdbNo)")
                    .font(Theme.Typography.badge)
                    .foregroundStyle(Theme.Colors.label3)
            }
            if let ms = durationMs, ms > 0 {
                Text(verbatim: "· \(VideoDetailView.duration(minutes: max(1, Int((Double(ms) / 60_000).rounded()))))")
                    .font(Theme.Typography.cardMeta)
                    .foregroundStyle(Theme.Colors.label2)
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: codeLine))
    }

    /// The same line as one text, for VoiceOver.
    private var codeLine: String {
        var parts = [String(localized: "E\(episodeNo)", bundle: .localized)]
        if let tmdbNo { parts.append(String(tmdbNo)) }
        if let ms = durationMs, ms > 0 {
            parts.append(VideoDetailView.duration(minutes: max(1, Int((Double(ms) / 60_000).rounded()))))
        }
        return parts.joined(separator: " · ")
    }
}
