import Foundation

/// Why the TV asks for its offer.
public enum OfferCheckReason: String, Sendable {
    /// The app started.
    case launch
    /// The app came back on screen.
    case resume
    /// The TV started the app by itself (Android TV's autostart).
    case autostart
    /// `sendto.offered`, or the event stream (re)connected: an offer sent while it was down was missed.
    case event
    /// A profile was picked on «Кто смотрит?».
    case profileChosen
}

/// The time the coordinator lives by: the real clock, or a test's.
public struct OfferClock: Sendable {
    public let now: @Sendable () -> Date
    public let sleep: @Sendable (TimeInterval) async throws -> Void

    public init(now: @escaping @Sendable () -> Date, sleep: @escaping @Sendable (TimeInterval) async throws -> Void) {
        self.now = now
        self.sleep = sleep
    }

    public static let system = OfferClock(now: { Date() }, sleep: { seconds in
        try await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
    })
}

/// What «Watch» starts: the app's players.
@MainActor
public protocol OfferPlayer {
    /// A library title from `startSec` (the server already wrote that place to the TV's history).
    func playItem(id: Int, startSec: Double, offer: Offer) async
    /// An addon's stream: `POST x/app/run` of `addon` with `request` (its way, play-ref and start come
    /// from the offer).
    func runOnline(addon: String, request: WayRunRequest, offer: Offer) async
}

/// The TV's «Продолжить на TV» offers: asks the server for the pending one (at launch, on return, after
/// autostart, after a profile was picked, on `sendto.offered` and after every connection of the event
/// stream), holds the one the banner shows, and answers it.
///
/// - One request at a time: a check asked for while one runs makes that one ask once more after it.
/// - An offer is shown once: asked again (by the launch and by the event of the same send), the same id
///   is not shown a second time once it was answered, hidden or expired.
/// - Nothing is shown or asked while «Кто смотрит?» is open (`isPickingProfile`).
/// - It hides at `expiresAt` by its own timer: the server sends no `sendto.cleared` for an expired offer.
/// - It never plays anything by itself: only `watch` does.
@MainActor
public final class OfferCoordinator {
    /// The offer on screen, if any.
    public private(set) var current: Offer? {
        didSet { if oldValue != current { onChange?(current) } }
    }
    /// «Watch» is waiting for the server.
    public private(set) var isAnswering = false {
        didSet { if oldValue != isAnswering { onChange?(current) } }
    }
    /// «Кто смотрит?» is open: no banner and no checks; the pick asks again (`profileChosen`).
    public var isPickingProfile = false {
        didSet {
            guard isPickingProfile, !oldValue else { return }
            generation += 1
            hideUnanswered()
        }
    }

    /// The banner redraws.
    public var onChange: ((Offer?) -> Void)?
    /// «Watch» failed: the server's refusal (`403` when the TV's profile may not play it, `409` from the
    /// addon) closes the banner; its text is the server's.
    public var onFailure: ((Error) -> Void)?
    /// A check was answered `401`.
    public var onUnauthorized: (() -> Void)?

    private var service: OfferService?
    private let clock: OfferClock
    /// Ids of the offers shown (or answered) already: never shown again.
    private var seen: Set<Int> = []
    private var running: Task<Void, Never>?
    private var again = false
    private var expiry: Task<Void, Never>?
    /// Grows on every profile change and picker: an answer that comes back after it is dropped.
    private var generation = 0

    public init(service: OfferService? = nil, clock: OfferClock = .system) {
        self.service = service
        self.clock = clock
    }

    /// The signed-in profile's client (nil when nobody is signed in). A new profile hides the offer
    /// of the last one; whoever is signed in next may still be shown it.
    public func setService(_ service: OfferService?) {
        generation += 1
        hideUnanswered()
        self.service = service
    }

    /// `setService` only when `service` is another object than the one in use (the same profile's
    /// client again changes nothing).
    public func setServiceIfChanged(_ service: (any OfferService & AnyObject)?) {
        switch (self.service.map { $0 as AnyObject }, service) {
        case (nil, nil): return
        case let (old?, new?) where old === new: return
        default: setService(service)
        }
    }

    /// Asks the server for the TV's offer, unless a profile is being picked. Returns when the answer is
    /// in (and, when a check was already running, when that one and its repeat are done).
    public func check(_ reason: OfferCheckReason) async {
        guard service != nil, !isPickingProfile else { return }
        if let running {
            again = true
            await running.value
            return
        }
        let task = Task { await runChecks() }
        running = task
        await task.value
    }

    private func runChecks() async {
        repeat {
            again = false
            await fetch()
        } while again && service != nil && !isPickingProfile
        running = nil
    }

    private func fetch() async {
        guard let service else { return }
        let asked = generation
        let offer: Offer?
        do {
            offer = try await service.pendingOffer()
        } catch let error as APIError where error.statusCode == 401 {
            if asked == generation { onUnauthorized?() }
            return
        } catch {
            return // offline or a failing server: the next check asks again
        }
        guard asked == generation, !isPickingProfile else { return }
        apply(offer)
    }

    private func apply(_ offer: Offer?) {
        guard let offer, offer.expiresAt > clock.now() else {
            // None any more (answered on another TV session, replaced, expired).
            if current != nil { hide() }
            return
        }
        if current?.id == offer.id {
            current = offer
            return
        }
        guard !seen.contains(offer.id) else {
            if current != nil { hide() }
            return
        }
        seen.insert(offer.id)
        show(offer)
    }

    private func show(_ offer: Offer) {
        current = offer
        expiry?.cancel()
        let clock = clock
        let wait = offer.expiresAt.timeIntervalSince(clock.now())
        expiry = Task { [weak self] in
            if wait > 0 { try? await clock.sleep(wait) }
            guard !Task.isCancelled, let self, self.current?.id == offer.id else { return }
            self.hide()
        }
    }

    private func hide() {
        expiry?.cancel()
        expiry = nil
        current = nil
    }

    /// Hidden without an answer (another profile, the picker): it may be shown again.
    private func hideUnanswered() {
        if let current { seen.remove(current.id) }
        hide()
    }

    /// An event of the stream: `sendto.offered` asks for the offer; `sendto.cleared` of the offer on
    /// screen (answered elsewhere, or replaced by a newer one) hides it.
    public func onEvent(_ event: ServerEvent) {
        switch event.type {
        case ServerEvent.sendtoOffered:
            Task { await check(.event) }
        case ServerEvent.sendtoCleared:
            guard let data = event.decoded(SendtoEventData.self) else { return }
            seen.insert(data.id)
            if current?.id == data.id { hide() }
        default:
            break
        }
    }

    /// «Watch»: the server takes the place over for the TV's profile, then `player` plays it from there.
    /// A refusal (`403`, `409`, a gone offer) closes the banner and goes to `onFailure` with the server's
    /// text; a server fault (5xx) or a failure to reach the server goes there too but keeps the banner, so
    /// it can be pressed again.
    @discardableResult
    public func watch(player: OfferPlayer) async -> AcceptedOffer? {
        guard let offer = current, let service, !isAnswering else { return nil }
        isAnswering = true
        defer { isAnswering = false }
        let accepted: AcceptedOffer
        do {
            accepted = try await service.acceptOffer(id: offer.id)
        } catch is CancellationError {
            return nil
        } catch let error as APIError {
            // A refusal (4xx) is final: the banner closes. A server fault (502 from the addon, 503 from the
            // title service) leaves the offer as it is, like an unreachable server: to be pressed again.
            if case .server(let status, _, _, _) = error, (400..<500).contains(status), current?.id == offer.id { hide() }
            onFailure?(error)
            return nil
        } catch {
            onFailure?(error)
            return nil
        }
        if current?.id == offer.id { hide() }
        if let item = accepted.item {
            await player.playItem(id: item.id, startSec: accepted.startSec, offer: offer)
        } else if let online = accepted.online {
            await player.runOnline(addon: online.addon, request: online.runRequest(startSec: accepted.startSec), offer: offer)
        }
        return accepted
    }

    /// «Not now»: the banner closes and the server drops the offer. Nothing while «Watch» waits for its
    /// answer: a second press there (the focus moved meanwhile) never declines.
    public func notNow() async {
        guard !isAnswering, let offer = current else { return }
        hide()
        try? await service?.declineOffer(id: offer.id)
    }
}
