import AntresolKit
import SwiftUI

/// The words of an offer's sound: its name, else that it is the original, its studio, kind or language; "" when
/// unknown.
extension RankedOffer {
    var soundText: String {
        if !voice.isEmpty, !VoiceWords.sayNothing(voice) { return voice }
        if original { return String(localized: "Original", bundle: .localized) }
        if !studio.isEmpty { return studio }
        switch dub {
        case "dub": return String(localized: "Dubbed", bundle: .localized)
        case "multi": return String(localized: "Multi-voice", bundle: .localized)
        case "single": return String(localized: "Single voice", bundle: .localized)
        default:
            let name = voiceLang.isEmpty ? "" : AppLanguage.stored.locale.localizedString(forLanguageCode: voiceLang) ?? ""
            return name.prefix(1).uppercased() + name.dropFirst()
        }
    }

    /// A row's words: «1080p HDR · Дубляж», of them what is known; where it comes from when nothing is.
    var rowTitle: String {
        let known = [quality, soundText].filter { !$0.isEmpty }.joined(separator: " · ")
        return known.isEmpty ? label : known
    }

    /// The quiet line under a row: where it comes from, or that it has to be fetched first; "" when the row's words say it.
    var sourceText: String {
        prepares ? String(localized: "needs preparing", bundle: .localized) : rowTitle == label ? "" : label
    }
}

extension OfferInstead {
    /// «Play online · <voice>».
    var title: String {
        [String(localized: "Play online", bundle: .localized), offer.soundText].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// «Play online · <voice>» beside a slow start: after `mainAfter` without a picture it is the accent pill, and takes
/// the focus unless the viewer moved it meanwhile. Nothing starts by itself.
struct InsteadButton: View {
    let instead: OfferInstead
    let action: () -> Void

    @State private var main = false
    @State private var moved = false
    @State private var appeared = Date()
    @FocusState private var focused: Bool

    /// The focus still settles by itself this long after the button comes up.
    private static let settle: TimeInterval = 1

    var body: some View {
        Button(action: action) {
            Label {
                Text(verbatim: instead.title)
                    .lineLimit(1)
                    .frame(maxWidth: Theme.Layout.pillDetailWidth)
            } icon: {
                Image(systemName: "play.fill")
            }
        }
        .buttonStyle(PillButtonStyle(kind: main ? .accent : .glass))
        .fixedSize(horizontal: true, vertical: false)
        .focused($focused)
        .accessibilityIdentifier("offer.instead")
        .onAppear { appeared = Date() }
        .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.didUpdateNotification)) { _ in
            if Date().timeIntervalSince(appeared) > Self.settle { moved = true }
        }
        .task(id: instead.since) {
            let left = OfferInstead.mainAfter - Date().timeIntervalSince(instead.since)
            if left > 0 { try? await Task.sleep(for: .seconds(left)) }
            guard !Task.isCancelled else { return }
            main = instead.isMain(at: Date())
            if main && !moved { focused = true }
        }
    }
}

extension BestOffer {
    /// The offers of a title's page, wired to the session, the ways and the player. `card`: the title's card for
    /// the chooser and the player.
    static func page(
        card: @escaping () -> Card, appState: AppState, addons: AddonWays, playback: PlaybackCoordinator
    ) -> BestOffer {
        let choices = TitleChoices(scope: appState.currentUser.map { String($0.id) } ?? "")
        return BestOffer(deps: OfferDependencies(
            owner: { appState.client.map { "\($0.baseURL.absoluteString)|\($0.token ?? "")" } ?? "" },
            caps: { PlayerDevice.offerCaps },
            offers: { target, request in
                guard let client = appState.client else { throw CancellationError() }
                return try await client.titleOffers(kind: target.kind, tmdbId: target.tmdbId, request)
            },
            inContinue: { target in
                guard let client = appState.client else { throw CancellationError() }
                let shelves = try await client.home(online: true).shelves
                return (shelves.first { $0.id == "continue" }?.cards ?? []).contains {
                    // a Family's card of a member is their place, not this profile's
                    $0.viewer == nil && $0.titleKind == target.kind && $0.tmdbId == target.tmdbId
                }
            },
            choice: { choices.choice(kind: $0.kind, tmdbId: $0.tmdbId) },
            remember: { choice, target in
                choices.remember(choice, kind: target.kind, tmdbId: target.tmdbId)
                // a row picked by hand is the title's way too (its episodes, and «Play» without offers)
                if case .offer(let row) = choice, let way = addons.way(addon: row.addonId, id: row.way) {
                    addons.remember(way, for: target)
                }
            },
            run: { row, subject, start in
                var shown = card()
                if let season = subject.target.season, let episode = subject.target.episode {
                    shown.subtitle = String(localized: "S\(season), E\(episode)", bundle: .localized)
                }
                return await addons.runOffer(
                    WayLaunch(way: row.way, target: subject.target, card: shown), ref: row.offer.ref, start: start,
                    appState: appState, playback: playback
                )
            },
            todayWay: { addons.menu(for: $0)?.defaultWay.id },
            say: { appState.showNotice($0 ?? String(localized: "The server couldn't complete the request.", bundle: .localized)) }
        ))
    }
}

/// The rows of the menu beside «Play» where the server says what can start the title, best first: the one «Play» starts
/// is ticked, a row plays and is the title's choice from now on. Then «Audio & quality…», the choice by steps, of the
/// one way or of each in a menu of its own. The system draws all of it.
struct OfferMenuItems: View {
    let offers: BestOffer
    /// What the menu shows: the model's rows, or those it was opened with.
    let rows: [OfferRow]
    let ways: [AddonWay]
    /// «Audio & quality…» of a way.
    let choose: (AddonWay) -> Void

    var body: some View {
        let ticked = offers.shown?.id
        // where every row comes from is said only where it tells the rows apart
        let sources = Set(rows.map(\.offer.sourceText)).count > 1
        Section {
            ForEach(rows) { row in
                Toggle(isOn: Binding(get: { row.id == ticked }, set: { _ in offers.pick(row) })) {
                    Text(verbatim: row.offer.rowTitle)
                    if sources, !row.offer.sourceText.isEmpty { Text(verbatim: row.offer.sourceText) }
                }
                .accessibilityIdentifier("offer.row")
            }
        } header: {
            if !offers.missingVoice.isEmpty { Text("No “\(offers.missingVoice)” yet") }
        }
        Section {
            if ways.count > 1 {
                Menu {
                    ForEach(ways) { way in
                        Button { choose(way) } label: { Text(verbatim: way.label) }
                    }
                } label: {
                    Label("Audio & quality…", systemImage: WayIcon.list.symbolName)
                }
                .accessibilityIdentifier("offer.other")
            } else if let way = ways.first {
                Button { choose(way) } label: { Label("Audio & quality…", systemImage: WayIcon.list.symbolName) }
                    .accessibilityIdentifier("offer.other")
            }
        }
    }
}
