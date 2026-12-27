import AntresolKit
import SwiftUI

/// What the list of a title's offers was closed with: acted on once it is gone (a player cannot come up over it).
enum OfferListChoice {
    case offer(OfferRow)
    case way(AddonWay)
    case audioAndQuality(AddonWay)
}

/// The words of an offer's sound: its name, else that it is the original, its studio, kind or language; "" when
/// unknown.
extension RankedOffer {
    var soundText: String {
        if !voice.isEmpty { return voice }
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

    /// The quiet end of a row: where it comes from, or that it has to be fetched first.
    var sourceText: String {
        prepares ? String(localized: "needs preparing", bundle: .localized) : label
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
    /// The line under «Play»: «4K HDR · Дубляж», with «“X” пока нет» before the sound when the series' habitual voice
    /// is not offered.
    var line: String {
        if searching { return String(localized: "Finding the best source…", bundle: .localized) }
        return detail(sound: \.soundText) { String(localized: "No “\($0)” yet", bundle: .localized) }
    }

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

/// The list behind the arrow beside «Play»: what can start the title, best first (the one «Play» starts ticked),
/// then «Audio & quality…», today's choice by steps. Rows that come while it is open are added below.
struct OfferListView: View {
    let title: String
    let offers: BestOffer
    /// The title's ways and the one «Play» runs without offers.
    let menu: WayMenu
    let choose: (OfferListChoice) -> Void

    @State private var held: [OfferRow] = []
    /// «Audio & quality…» with several ways shows them first.
    @State private var showsWays = false
    @FocusState private var focused: String?

    private static let otherKey = "other"

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: title)
                    .font(Theme.Typography.eyebrow)
                    .tracking(2)
                    .textCase(.uppercase)
                    .foregroundStyle(Theme.Colors.label2)
                    .lineLimit(2)
                Text(showsWays ? LocalizedStringKey("Ways to Watch") : LocalizedStringKey("Watch"))
                    .font(Theme.Typography.pageTitle)
                    .foregroundStyle(Theme.Colors.label)
                    .accessibilityAddTraits(.isHeader)
            }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 8) {
                    if showsWays {
                        ways
                    } else {
                        offerRows
                    }
                }
                .padding(.horizontal, Theme.Layout.listRowInset)
                .padding(.vertical, 12)
            }
            .scrollClipDisabled()
            .listRowOutdent()
        }
        .frame(maxWidth: Theme.Layout.offerListWidth, alignment: .leading)
        .padding(.horizontal, Theme.Layout.margin)
        .padding(.vertical, 56)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.Colors.background.ignoresSafeArea())
        .defaultFocus($focused, offers.shown?.id ?? offers.rows.first?.id)
        .onAppear { held = offers.rows }
        .onChange(of: offers.rows) { _, rows in held = OfferRules.addBelow(held, rows) }
        // Menu from the ways goes back to the offers
        .onExitCommand(perform: showsWays ? { showsWays = false } : nil)
    }

    @ViewBuilder
    private var offerRows: some View {
        let ticked = offers.shown?.id
        ForEach(held) { row in
            Button {
                choose(.offer(row))
            } label: {
                OfferRowLabel(offer: row.offer, ticked: row.id == ticked)
            }
            .buttonStyle(ListRowButtonStyle())
            .focused($focused, equals: row.id)
            .accessibilityAddTraits(row.id == ticked ? .isSelected : [])
            .accessibilityIdentifier("offer.row")
        }
        Rectangle()
            .fill(Theme.Colors.hairline)
            .frame(height: 2)
            .padding(.horizontal, Theme.Layout.listRowInset)
            .padding(.vertical, 10)
        Button {
            if menu.rows.count > 1 {
                showsWays = true
                focused = menu.defaultWay.id
            } else {
                choose(.audioAndQuality(menu.defaultWay))
            }
        } label: {
            HStack(spacing: 24) {
                Color.clear.frame(width: Theme.Layout.offerCheck, height: 1)
                Text("Audio & quality…")
                    .font(Theme.Typography.headline)
                Spacer(minLength: 24)
                Image(systemName: "chevron.right")
                    .font(Theme.Typography.headline)
                    .opacity(0.6)
            }
            .padding(.vertical, 14)
        }
        .buttonStyle(ListRowButtonStyle())
        .focused($focused, equals: Self.otherKey)
        .accessibilityIdentifier("offer.other")
    }

    /// The menu of the ways, as it is without offers.
    @ViewBuilder
    private var ways: some View {
        ForEach(menu.rows) { row in
            Button {
                choose(.way(row.way))
            } label: {
                HStack(spacing: 24) {
                    Image(systemName: "checkmark")
                        .font(Theme.Typography.headline)
                        .opacity(row.isDefault ? 1 : 0)
                        .frame(width: Theme.Layout.offerCheck)
                    Text(verbatim: row.title)
                        .font(Theme.Typography.headline)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 14)
            }
            .buttonStyle(ListRowButtonStyle())
            .focused($focused, equals: row.id)
        }
        Button {
            choose(.audioAndQuality(menu.defaultWay))
        } label: {
            HStack(spacing: 24) {
                Image(systemName: WayIcon.list.symbolName)
                    .font(Theme.Typography.headline)
                    .frame(width: Theme.Layout.offerCheck)
                Text("Audio & quality…")
                    .font(Theme.Typography.headline)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 14)
        }
        .buttonStyle(ListRowButtonStyle())
    }
}

/// One offer: the tick, the picture, the sound and, quiet at the end, the source.
private struct OfferRowLabel: View {
    let offer: RankedOffer
    let ticked: Bool

    var body: some View {
        HStack(spacing: 24) {
            Image(systemName: "checkmark")
                .font(Theme.Typography.headline)
                .opacity(ticked ? 1 : 0)
                .frame(width: Theme.Layout.offerCheck)
            Text(verbatim: offer.quality)
                .font(Theme.Typography.headline)
                .lineLimit(1)
                .frame(width: Theme.Layout.offerQuality, alignment: .leading)
            Text(verbatim: offer.soundText)
                .font(Theme.Typography.headline)
                .lineLimit(2)
            Spacer(minLength: 24)
            Text(verbatim: offer.sourceText)
                .font(Theme.Typography.meta)
                .opacity(0.7)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
