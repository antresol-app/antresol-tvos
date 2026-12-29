import AntresolKit
import Foundation
import Observation

/// A way called for a title (or one of its episodes), with the card it is shown over: the chooser's
/// and the player's backdrop and name.
struct WayLaunch: Identifiable, Hashable {
    let id = UUID()
    let way: AddonWay
    let target: WayTarget
    let card: Card
    /// Where the chooser starts, for an entry of a catalogue no title fits (`target.tmdbId` 0); else nil.
    var ref: String?
}

/// A title off the library that a page opens by its TMDB id: what a search result of an addon
/// shows until the page has loaded.
struct TitleRef: Hashable {
    let kind: String
    let tmdbId: Int
    let title: String
    let year: Int?
    let poster: String

    init(_ found: AddonTitle) {
        kind = found.kind
        tmdbId = found.tmdbId
        title = found.title
        year = found.year
        poster = found.poster
    }

    init(kind: String, tmdbId: Int, title: String, year: Int?, poster: String) {
        self.kind = kind
        self.tmdbId = tmdbId
        self.title = title
        self.year = year
        self.poster = poster
    }

    /// The page of an online card of Home (a title off the library with a TMDB id); nil for any other card.
    init?(card: Card) {
        guard card.isOnline else { return nil }
        kind = card.titleKind
        tmdbId = card.tmdbId
        title = card.title
        year = card.year
        poster = card.poster
    }

    /// The artwork card of the title.
    var card: Card {
        Card(id: 0, kind: ItemKind(rawValue: kind), title: title, year: year, poster: poster, onServer: false)
    }
}

extension Card {
    /// The page a card opens: a title off the library's own page, else the library item's.
    var route: Route {
        guard case .title = page, let ref = TitleRef(card: self) else { return .item(self) }
        return .title(ref)
    }
}

/// The ways the signed-in profile's addons offer, found once per sign-in (`AddonCatalog`), and the
/// chooser they open. Nothing is offered without addons, to a kid's profile, or when the server
/// answers nothing: the pages then show no new button.
@MainActor
@Observable
final class AddonWays {
    /// What the addons offer, as of the last `load`.
    private(set) var snapshot = AddonCatalogSnapshot.empty
    /// The chooser on screen, if any.
    var sheet: WayLaunch?
    /// Tells when the chooser has gone from the screen.
    @ObservationIgnored let sheetWatch = SheetWatch()
    /// The run in flight: one at a time, and only the way's button on the title or episode it was
    /// started for shows it (`isRunning`); every other press waits.
    private(set) var runs = WayRunGate()
    /// Goes up when a way did something whose state the pages show (a copy begun, cancelled).
    private(set) var revision = 0

    /// Goes up when the way «Play» runs for a title changes, so the buttons that name it redraw.
    private(set) var defaultsRevision = 0

    @ObservationIgnored private var defaults = WayDefaults()
    @ObservationIgnored private var defaultsScope = ""
    @ObservationIgnored private var catalog: AddonCatalog?
    @ObservationIgnored private weak var catalogClient: APIClient?
    @ObservationIgnored private var lastLoad: Date?
    /// Counts `invalidate()`s: a look that one overtook is not shown.
    @ObservationIgnored private var invalidations = 0

    /// The catalogue picked beside a page's title (`movie`, `series`), by addon; none: the library. Kept while the
    /// app runs.
    var catalogChoice: [String: String] = [:]
    /// The last run made from the chooser: a way chosen by hand, which a title page's offers take note of.
    private(set) var chooserRun: ChooserRun?

    struct ChooserRun: Equatable {
        let id = UUID()
        let wayId: String
        let target: WayTarget
    }

    /// A refresh asked for sooner than this after the last load does nothing.
    private static let refreshGap: TimeInterval = 30

    /// The ways offered for `target`, in order.
    func ways(for target: WayTarget, role: WayRole? = nil) -> [AddonWay] {
        snapshot.ways(for: target, role: role)
    }

    /// The catalogues with titles of `kind`.
    func catalogs(_ kind: String) -> [AddonCatalogEntry] {
        snapshot.catalogs(kind: kind)
    }

    /// The addon's way `wayId`, whatever it is offered for.
    func way(addon: String, id wayId: String) -> AddonWay? {
        snapshot.ways.first { $0.addonId == addon && $0.way.id == wayId }
    }

    func ranFromChooser(_ launch: WayLaunch) {
        guard launch.way.role == .watch else { return }
        chooserRun = ChooserRun(wayId: launch.way.id, target: launch.target)
    }

    /// The ways that watch `target`, as «Play» and its menu show them: the way remembered for the
    /// title (else the first) is the default. nil when no way watches it.
    func menu(for target: WayTarget) -> WayMenu? {
        _ = defaultsRevision
        return defaults.menu(for: snapshot.ways(for: target, role: .watch), target: target)
    }

    /// The way that watches `target` for the addon `addonId` (any addon when nil): the one remembered for the title when
    /// that addon has it, else the addon's first. nil when it offers none.
    func watchWay(of addonId: String?, for target: WayTarget) -> AddonWay? {
        let offered = snapshot.ways(for: target, role: .watch)
        let theirs = addonId.map { id in offered.filter { $0.addonId == id } } ?? offered
        let chosen = menu(for: target)?.defaultWay
        return theirs.first { $0.id == chosen?.id } ?? theirs.first
    }

    /// `way` is what «Play» runs for the title of `target` from now on.
    func remember(_ way: AddonWay, for target: WayTarget) {
        defaults.remember(way.id, for: target)
        defaultsRevision += 1
    }

    /// `way`'s run for `target` itself is under way: its button shows the spinner, no other does.
    func isRunning(_ way: AddonWay, for target: WayTarget) -> Bool {
        runs.isRunning(way.id, for: target)
    }

    /// Some way's run for `target` itself is under way (an episode's card shows it).
    func isRunning(for target: WayTarget) -> Bool {
        runs.isRunning(for: target)
    }

    /// Finds what the addons offer (from the session's cache when it has it). `refresh` looks
    /// again: Home's counterpart of pull-to-refresh, which tvOS has no gesture for. `changed`:
    /// the server said the addons changed, so a look made a moment ago is out of date.
    func load(using appState: AppState, refresh: Bool = false, changed: Bool = false) async {
        appState.onAddonsChanged = { [weak self, weak appState] missed in
            guard let self, let appState else { return }
            Task { await self.load(using: appState, refresh: true, changed: !missed) }
        }
        if let user = appState.currentUser, defaultsScope != String(user.id) {
            defaultsScope = String(user.id)
            defaults = WayDefaults(scope: defaultsScope)
            defaultsRevision += 1
        }
        guard let client = appState.client, let user = appState.currentUser, !user.isKid else {
            catalog = nil
            catalogClient = nil
            if !snapshot.isEmpty { snapshot = .empty }
            return
        }
        if catalog == nil || catalogClient !== client {
            catalog = AddonCatalog(client: client)
            catalogClient = client
            snapshot = .empty
            lastLoad = Date()
        } else if refresh {
            // A look that began a moment ago (the shell's own, at launch) is as good.
            if !changed, let lastLoad, Date().timeIntervalSince(lastLoad) < Self.refreshGap { return }
            lastLoad = Date()
            invalidations += 1
            await catalog?.invalidate()
        }
        guard let catalog else { return }
        let asked = invalidations
        let found = await catalog.snapshot()
        guard catalogClient === client, asked == invalidations, !Task.isCancelled else { return }
        if found != snapshot { snapshot = found }
    }

    // MARK: Calling a way

    /// A way's button was pressed. A way that watches runs at once with the remembered or best
    /// choice (and opens the chooser only if the addon has none); one that keeps a copy, or one
    /// asked to `choose`, opens the chooser. A second press while a run is under way does nothing.
    func start(_ launch: WayLaunch, choose: Bool, appState: AppState, playback: PlaybackCoordinator) {
        if choose || launch.way.role == .keep {
            sheet = launch
            return
        }
        let key = WayRunKey(wayId: launch.way.id, target: launch.target)
        guard runs.begin(key) else { return }
        Task {
            defer { runs.end(key) }
            do {
                let (result, request) = try await perform(launch, ref: nil, quick: true, appState: appState)
                finish(result, request: request, launch: launch, appState: appState, playback: playback)
            } catch {
                report(error, appState: appState)
            }
        }
    }

    /// Select on an online card of Home: its addon plays the title on from its own record at once (a member's place on
    /// the Family's «Продолжить» first becomes this profile's own). `fallback` opens the title's page instead when
    /// nothing can start it here (the addon offers no way for it yet, or the card is no addon's), or when the start
    /// failed (the place could not be taken, or the addon or the server answered the run with an error): the failure's
    /// words show too, over the page. An error the whole app answers (the session is gone, the profile is blocked from
    /// here, the server is out of reach) opens nothing: the page would meet the same wall (`APIError.isAppWide`). An
    /// addon that needs a choice opens the chooser: that is no failure.
    func playOnline(_ card: Card, appState: AppState, playback: PlaybackCoordinator, fallback: @escaping () -> Void) {
        guard let online = card.onlineStart, let way = watchWay(of: online.addonId, for: online.target), let client = appState.client else {
            fallback()
            return
        }
        let launch = WayLaunch(way: way, target: online.target, card: card)
        // One start at a time: the slot is held from the place being taken (a member's card) until the run answers.
        let key = WayRunKey(wayId: way.id, target: online.target)
        guard runs.begin(key) else { return }
        Task {
            defer { runs.end(key) }
            switch await client.startOnline(online, way: way.way.id, maxHeight: PlayerDevice.maxHeight) {
            case .answered(let result, let request):
                finish(result, request: request, launch: launch, appState: appState, playback: playback)
            case .failed(let error, let opensPage):
                report(error, appState: appState)
                if opensPage { fallback() }
            }
        }
    }

    /// Runs an offer's `ref`, holding the one run slot. A row picked `byHand` shows why it did not start, or opens
    /// the chooser when the addon asks; a start made by itself leaves both to the next try.
    func runOffer(
        _ launch: WayLaunch, ref: String, start: OfferStart, appState: AppState, playback: PlaybackCoordinator
    ) async -> OfferStartEnd {
        let byHand = start.byHand
        let key = WayRunKey(wayId: launch.way.id, target: launch.target)
        guard runs.begin(key) else { return .failed(stop: true) }
        defer { runs.end(key) }
        do {
            let (result, request) = try await perform(launch, ref: ref, quick: false, appState: appState)
            if case .pick = result {
                guard byHand else { return .failed(stop: false) }
                sheet = launch
                return .started
            }
            // dropped for the stream offered instead: no player for this one
            if start.instead != nil { try Task.checkCancellation() }
            finish(result, request: request, launch: launch, byHand: byHand, voices: start.voices, instead: start.instead,
                   appState: appState, playback: playback)
            return .started
        } catch {
            // nothing is said of a dropped run
            if Task.isCancelled { return .failed(stop: true) }
            let status = (error as? APIError)?.statusCode
            // the way is gone from the addon: look at what it offers again
            if status == 404 { Task { await load(using: appState, refresh: true) } }
            let stop = (error as? APIError)?.isAppWide ?? (error is CancellationError)
            if byHand || stop {
                report(error, appState: appState)
                return .failed(stop: stop)
            }
            return .failed(stop: false, words: AppState.userMessage(for: error))
        }
    }

    /// `POST x/app/run` for `launch` (the choice `ref` made in the chooser, or the quick run).
    /// `startSec`: where a stream starts (the chooser opened over a playing stream continues from
    /// there); left out, the addon starts where the person left off.
    func perform(
        _ launch: WayLaunch, ref: String?, quick: Bool, refresh: Bool = false, startSec: Double? = nil, appState: AppState
    ) async throws -> (WayRunResult, WayRunRequest) {
        guard let client = appState.client else { throw CancellationError() }
        let request = WayRunRequest(
            way: launch.way.way.id, target: launch.target, ref: ref, startSec: startSec,
            maxHeight: PlayerDevice.maxHeight, quick: quick, refresh: refresh
        )
        return (try await client.wayRun(addon: launch.way.addonId, request), request)
    }

    /// What a run's answer does: plays the stream, says what was done, or (for a quick run with no
    /// remembered choice) opens the chooser.
    /// `byHand`, `voices`: the viewer picked this voice, and what there was to choose from, told with the position.
    func finish(
        _ result: WayRunResult, request: WayRunRequest, launch: WayLaunch, byHand: Bool = false, voices: [String] = [],
        instead: OfferInstead? = nil, appState: AppState, playback: PlaybackCoordinator
    ) {
        switch result {
        case .input(let id):
            playback.playWay(launch, source: .input(id), run: request, byHand: byHand, voices: voices, instead: instead)
        case .play(let play):
            playback.playWay(launch, source: .stream(play), run: request, byHand: byHand, voices: voices, instead: instead)
        case .done(let text):
            if !text.isEmpty { appState.showNotice(text) }
            changed()
        case .pick:
            if request.quick == true { sheet = launch }
        }
    }

    /// Something a way started or stopped: pages ask for the states again.
    func changed() {
        revision += 1
    }

    /// Shows a failed call's own message (the server's words, as it sent them).
    func report(_ error: Error, appState: AppState) {
        guard !(error is CancellationError), let message = appState.message(for: error) else { return }
        appState.showNotice(message)
    }
}

/// The state of what the ways of a page started (a copy being made), polled while any is active.
@MainActor
@Observable
final class WayStateModel {
    /// By `AddonWay.id`.
    private(set) var states: [String: WayState] = [:]

    /// Asks for the states of the keep ways among `ways` once, and again every
    /// `WayStatePolling.interval` seconds while any is active. Cancelling the task ends it.
    func poll(target: WayTarget, ways: [AddonWay], using appState: AppState) async {
        let keep = ways.filter { $0.role == .keep }
        guard !keep.isEmpty, let client = appState.client else {
            if !states.isEmpty { states = [:] }
            return
        }
        let addons = Array(Set(keep.map(\.addonId))).sorted()
        while !Task.isCancelled {
            var fresh: [String: WayState] = [:]
            await withTaskGroup(of: (String, [String: WayState]?).self) { group in
                for addon in addons {
                    group.addTask { (addon, try? await client.wayStates(addon: addon, target: target)) }
                }
                for await (addon, answer) in group {
                    for way in keep where way.addonId == addon {
                        // An addon that did not answer keeps what it showed.
                        if let state = answer?[way.way.id] ?? (answer == nil ? states[way.id] : nil) {
                            fresh[way.id] = state
                        }
                    }
                }
            }
            guard !Task.isCancelled else { return }
            if states != fresh { states = fresh }
            guard WayStatePolling.shouldContinue(fresh) else { return }
            try? await Task.sleep(for: .seconds(WayStatePolling.interval))
        }
    }

    /// «Cancel» on an active way: `POST x/app/cancel`, then the pages ask again.
    func cancel(_ way: AddonWay, target: WayTarget, appState: AppState, addons: AddonWays) async {
        guard let client = appState.client else { return }
        do {
            let notice = try await client.wayCancel(addon: way.addonId, WayCancelRequest(way: way.way.id, target: target))
            if let notice, !notice.isEmpty { appState.showNotice(notice) }
        } catch {
            addons.report(error, appState: appState)
        }
        addons.changed()
    }
}
