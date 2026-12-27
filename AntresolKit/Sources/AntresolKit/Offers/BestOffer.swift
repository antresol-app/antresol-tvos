import Foundation
import Observation

/// A title off the library whose offers are wanted: the movie, or the show's episode «Play» starts.
public struct OfferSubject: Hashable, Sendable {
    /// The movie, or the episode (season and episode set).
    public var target: WayTarget
    /// The profile has watched in this title already.
    public var seen: Bool

    public init(target: WayTarget, seen: Bool = false) {
        self.target = target
        self.seen = seen
    }
}

/// «Play online»: the stream offered while a start in the habit's voice gathers its first seconds.
public struct OfferInstead: Sendable {
    /// How long without a picture before its button is the main one.
    public static let mainAfter: TimeInterval = 25

    public var offer: RankedOffer
    /// When the slow start began.
    public var since: Date
    /// Drops that start and plays the stream; called once.
    public var start: @MainActor @Sendable () -> Void

    public init(offer: RankedOffer, since: Date, start: @escaping @MainActor @Sendable () -> Void) {
        self.offer = offer
        self.since = since
        self.start = start
    }

    public func isMain(at now: Date) -> Bool { now.timeIntervalSince(since) >= Self.mainAfter }
}

/// How an offer is started.
public struct OfferStart: Sendable {
    /// The viewer picked it: its failure is shown.
    public var byHand: Bool
    /// The voices there were to choose from.
    public var voices: [String]
    /// A slow start: what is offered instead of waiting.
    public var instead: OfferInstead?

    public init(byHand: Bool = false, voices: [String] = [], instead: OfferInstead? = nil) {
        self.byHand = byHand
        self.voices = voices
        self.instead = instead
    }
}

/// How a start ended.
public enum OfferStartEnd: Sendable {
    case started
    /// It did not start. `stop`: nothing else is tried (the whole app answers this one, or the page is gone).
    /// `words`: why, when nothing was shown yet.
    case failed(stop: Bool, words: String? = nil)
}

/// What the offers of a page need of the app. Everything that leaves the device is here, so the rules can be
/// tried without a server.
public struct OfferDependencies {
    /// Who asks (the server and the profile's session): what one was told is not shown to another.
    public var owner: () -> String
    public var caps: () -> OfferCaps
    public var offers: (_ target: WayTarget, _ request: OffersRequest) async throws -> OffersAnswer
    /// Whether Home's «Continue Watching» has a place of this profile in the title.
    public var inContinue: (_ target: WayTarget) async throws -> Bool
    public var choice: (_ target: WayTarget) -> TitleChoice?
    public var remember: (_ choice: TitleChoice, _ target: WayTarget) -> Void
    public var run: (_ row: OfferRow, _ subject: OfferSubject, _ start: OfferStart) async -> OfferStartEnd
    /// The way remembered for the title, the one today's run takes (`AddonWay.id`); nil: none was.
    public var todayWay: (_ target: WayTarget) -> String?
    /// Shows why a start failed (nil: in general words).
    public var say: (_ words: String?) -> Void
    public var now: () -> Date
    public var sleep: (Duration) async throws -> Void

    public init(
        owner: @escaping () -> String, caps: @escaping () -> OfferCaps,
        offers: @escaping (WayTarget, OffersRequest) async throws -> OffersAnswer,
        inContinue: @escaping (WayTarget) async throws -> Bool,
        choice: @escaping (WayTarget) -> TitleChoice?, remember: @escaping (TitleChoice, WayTarget) -> Void,
        run: @escaping (OfferRow, OfferSubject, OfferStart) async -> OfferStartEnd,
        todayWay: @escaping (WayTarget) -> String? = { _ in nil },
        say: @escaping (String?) -> Void = { _ in },
        now: @escaping () -> Date = { Date() },
        sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.owner = owner
        self.caps = caps
        self.offers = offers
        self.inContinue = inContinue
        self.choice = choice
        self.remember = remember
        self.run = run
        self.todayWay = todayWay
        self.say = say
        self.now = now
        self.sleep = sleep
    }
}

/// The answers of the offers call, kept five minutes by who asked and what.
@MainActor
public final class OfferCache {
    public static let keep: TimeInterval = 5 * 60
    static let limit = 50
    public static let shared = OfferCache()

    private var kept: [(key: String, answer: OffersAnswer, at: Date)] = []

    public init() {}

    func answer(_ key: String, now: Date) -> OffersAnswer? {
        kept.first { $0.key == key && now.timeIntervalSince($0.at) < Self.keep }?.answer
    }

    func put(_ key: String, _ answer: OffersAnswer, now: Date) {
        kept.removeAll { $0.key == key }
        kept.append((key, answer, now))
        if kept.count > Self.limit { kept.removeFirst() }
    }
}

/// The offers of one title's page: asked 0.8 s after the page is there and again every 1.5 s while the server says
/// more may come, for at most 20 s and only while the page is on screen. `press` is the page's «Play», `pick` a row
/// of the list. Without offers (an older server or addon, a failure) `press` is the page's own «Play» at once.
@MainActor
@Observable
public final class BestOffer {
    public static let askAfter: Duration = .milliseconds(800)
    public static let askEvery: Duration = .milliseconds(1500)
    public static let askFor: TimeInterval = 20
    public static let playWaits: Duration = .milliseconds(2500)
    /// How often a press whose streams failed looks for one that has come since.
    public static let lookAgain: Duration = .milliseconds(300)

    private(set) var subject: OfferSubject?
    private var offers: [RankedOffer] = []
    private var habit: VoiceHabit?
    /// An answer may still come or grow.
    private var asking = false
    /// Home has a place in the title; nil while that is asked.
    private var inContinue: Bool?
    /// Bumped when the stored choice changed.
    private var chosen = 0
    /// A press waits for the offers, or an offer is being started.
    public private(set) var waiting = false
    public private(set) var starting = false
    public var busy: Bool { waiting || starting }
    /// The streams failed and the next one is waited for.
    private var looking = false
    /// A start is on its way: nothing else can be picked.
    public var locked: Bool { starting && !looking }
    /// The press waits on past `playWaits`, for a stream: the line under the button says so.
    public private(set) var searching = false
    /// The stream offered while the start now running is a slow one; nil with none.
    public private(set) var instead: OfferInstead?

    /// The ways that watch the subject now: the app keeps them current.
    public var ways: [AddonWay] = [] {
        didSet { if ways != oldValue { settle() } }
    }

    @ObservationIgnored public var deps: OfferDependencies
    @ObservationIgnored private let cache: OfferCache
    @ObservationIgnored private var visible = true
    @ObservationIgnored private var askTask: Task<Void, Never>?
    @ObservationIgnored private var continueTask: Task<Void, Never>?
    @ObservationIgnored private var pressTask: Task<Void, Never>?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var today: (() -> Void)?
    /// Time spent asking while on screen, before the current stretch (`since`).
    @ObservationIgnored private var spent: TimeInterval = 0
    @ObservationIgnored private var since: Date?
    @ObservationIgnored private var openedAt = Date.distantPast
    @ObservationIgnored private var over = false
    @ObservationIgnored private var generation = 0

    public init(deps: OfferDependencies, cache: OfferCache? = nil) {
        self.deps = deps
        self.cache = cache ?? .shared
    }

    // MARK: what the page draws

    /// Every offer some way here runs, best first.
    private var runnable: [OfferRow] { OfferRules.rows(offers, ways: ways) }

    /// The rows of the list.
    public var rows: [OfferRow] { OfferRules.list(runnable) }

    private var plan: OfferPlan {
        _ = chosen
        guard let subject else { return .today }
        var choice = deps.choice(subject.target)
        // a way picked once that no addon offers any more is no choice
        if case .way(let id) = choice, !ways.contains(where: { $0.id == id }) { choice = nil }
        return OfferRules.plan(rows: runnable, asking: asking, choice: choice, started: subject.seen ? true : inContinue,
                               today: todayWay, habitHere: habit?.here == true)
    }

    /// The way today's run takes: the one remembered for the title, else the first.
    private var todayWay: String? {
        guard let subject else { return nil }
        let remembered = deps.todayWay(subject.target)
        return (ways.first { $0.id == remembered } ?? ways.first)?.id
    }

    /// The offer «Play» starts, as the button names it; nil when it does what it does without offers.
    public var shown: OfferRow? {
        guard let row = plan.row else { return nil }
        return rows.first { $0.id == row.id } ?? row
    }

    /// The line under «Play»: the picture and the sound of the offer it starts, and `missing`'s words for the
    /// series' habitual voice in the sound's place, before it, when no offer has it; "" with nothing to say.
    public func detail(sound: (RankedOffer) -> String, missing: (String) -> String) -> String {
        let offer = shown?.offer
        let lacking = missingVoice.isEmpty ? nil : missing(missingVoice)
        return [offer?.quality, lacking, offer.map(sound)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The habitual voice `detail` says is not there: the part of it that gives way when the line is too long.
    public var missingVoice: String {
        guard let habit, !habit.here, shown?.offer.habit != true else { return "" }
        return habit.voice
    }

    /// The way picked by hand for this title (`AddonWay.id`), for today's run; nil: none was.
    public var chosenWay: String? {
        _ = chosen
        guard let subject, case .way(let id) = deps.choice(subject.target) else { return nil }
        return id
    }

    // MARK: the page

    /// The page shows `subject` (nil: nothing here has offers).
    public func attach(_ next: OfferSubject?) {
        guard next != subject else { return }
        stopAsking()
        stopWaiting()
        continueTask?.cancel()
        generation += 1
        subject = next
        offers = []
        habit = nil
        instead = nil
        inContinue = nil
        asking = next != nil
        spent = 0
        over = false
        openedAt = deps.now()
        guard next != nil else { return }
        askContinue()
        ask()
    }

    /// The page is on screen, or is not (another page or a player covers it, the app is in the background).
    public func setVisible(_ on: Bool) {
        guard on != visible else { return }
        visible = on
        if on {
            guard subject != nil else { return }
            // back from the player the title is watched in: asked again
            askContinue()
            ask()
        } else {
            stopAsking()
            stopWaiting()
        }
    }

    private func stopAsking() {
        askTask?.cancel()
        askTask = nil
        if let since { spent += deps.now().timeIntervalSince(since) }
        since = nil
    }

    private func askContinue() {
        continueTask?.cancel()
        guard let subject, !subject.seen else { return }
        continueTask = Task { [weak self] in
            guard let self else { return }
            let found: Bool
            do {
                found = try await self.deps.inContinue(subject.target)
            } catch {
                // not known: an earlier answer stands, else the title counts as not started
                found = self.inContinue ?? false
            }
            guard !Task.isCancelled else { return }
            self.inContinue = found
            self.settle()
        }
    }

    /// Asks now and while there is more to come; `atOnce`: without the wait after the page opened.
    private func ask(atOnce: Bool = false) {
        guard let subject, visible else { return }
        askTask?.cancel()
        askTask = Task { [weak self] in
            guard let self else { return }
            let target = subject.target
            let request = OffersRequest(caps: self.deps.caps(), season: target.season, episode: target.episode)
            let encoded = (try? JSONEncoder.sorted.encode(request)).map { String(decoding: $0, as: UTF8.self) } ?? ""
            let key = "\(self.deps.owner())|\(target.kind)|\(target.tmdbId)|\(encoded)"
            if let kept = self.cache.answer(key, now: self.deps.now()) {
                self.offers = kept.offers
                self.habit = kept.habit
                self.asking = kept.more && !self.over
                self.settle()
                if !kept.more { return }
            } else if self.over {
                // a page shown again after its answer went stale asks anew
                self.over = false
                self.spent = 0
                self.asking = true
            }
            if self.over { return }
            if !atOnce {
                let waited = self.deps.now().timeIntervalSince(self.openedAt)
                let left = Self.askAfter - .seconds(waited)
                if left > .zero { try? await self.deps.sleep(left) }
            }
            guard !Task.isCancelled else { return }
            self.since = self.deps.now()
            while !Task.isCancelled {
                do {
                    let answer = try await self.deps.offers(target, request)
                    guard !Task.isCancelled else { return }
                    self.cache.put(key, answer, now: self.deps.now())
                    let used = self.spent + self.deps.now().timeIntervalSince(self.since ?? self.deps.now())
                    self.over = !answer.more || used + 1.5 > Self.askFor
                    self.offers = answer.offers
                    self.habit = answer.habit
                    self.asking = !self.over
                    self.settle()
                    if self.over { return }
                } catch {
                    guard !Task.isCancelled else { return }
                    // an older server (404, 405), or one that cannot answer: what is here stays
                    self.over = true
                    self.asking = false
                    self.settle()
                    return
                }
                try? await self.deps.sleep(Self.askEvery)
            }
        }
    }

    // MARK: presses

    /// «Play»: starts the offer the button shows, else `today`. Pressed before the answer, it waits for it at most
    /// 2.5 s (up to `askFor` while it is better to `holdOn`), then does what it would do with what is there.
    public func press(today: @escaping () -> Void) {
        guard !busy else { return }
        guard case .wait = plan else { return act(plan, today: today) }
        waiting = true
        self.today = today
        // not asked yet: now
        if since == nil { ask(atOnce: true) }
        pressTask = Task { [weak self] in
            guard let self else { return }
            try? await self.deps.sleep(Self.playWaits)
            guard !Task.isCancelled, self.waiting else { return }
            if self.holdOn {
                self.searching = true
                try? await self.deps.sleep(.seconds(Self.askFor) - Self.playWaits)
                guard !Task.isCancelled, self.waiting else { return }
            }
            self.release()
        }
    }

    /// A press now would start a long fetch, or a way that may find nothing, while a stream may still come.
    private var holdOn: Bool {
        guard asking, case .wait(let row) = plan else { return false }
        guard let row else { return true }
        return row.offer.prepares && row != OfferRules.liveHabit(runnable)
    }

    /// Drops a press that waits: something else was chosen.
    public func stopWaiting() {
        pressTask?.cancel()
        waiting = false
        searching = false
        today = nil
        if looking {
            startTask?.cancel()
            looking = false
            starting = false
        }
    }

    /// Something changed: a waiting press goes on once it knows what to do.
    private func settle() {
        guard waiting else { return }
        // past its first wait the press goes on as soon as there is nothing left to hold on for
        if case .wait = plan, !searching || holdOn { return }
        pressTask?.cancel()
        release()
    }

    private func release() {
        waiting = false
        searching = false
        guard let today else { return }
        self.today = nil
        act(plan, today: today)
    }

    /// Starts the plan's offer; while a start fails, the other streams, `maxStarts` in all. When every one failed:
    /// today's run, or the failure's words where that run would be a long fetch or find nothing.
    private func act(_ plan: OfferPlan, today: @escaping () -> Void) {
        // a wait that ended with nothing to start: today's run, unless that would only fetch while something streams
        var stream: OfferRow?
        if case .wait = plan, OfferRules.todayFetches(todayWay, rows: runnable, asking: false) {
            stream = runnable.first { !$0.offer.prepares }
        }
        guard let row = plan.row ?? stream, let subject else { return today() }
        starting = true
        let mine = generation
        startTask = Task { [weak self] in
            guard let self else { return }
            var tried: [OfferRow] = []
            var why: String?
            var next: OfferRow? = row
            let until = self.deps.now().addingTimeInterval(Self.askFor)
            while let run = next {
                let end = await self.run(run, subject, byHand: false)
                // «Play online» took over
                if Task.isCancelled { return }
                guard case .failed(false, let words) = end, mine == self.generation, self.visible else {
                    self.starting = false
                    return
                }
                if tried.isEmpty { why = words }
                tried.append(run)
                next = await self.nextStream(after: tried, until: until)
                if Task.isCancelled { return }
            }
            self.starting = false
            // streams failed: a way that has offered nothing by now would only start a long search
            if !row.offer.prepares, OfferRules.todayFetches(self.todayWay, rows: self.runnable, asking: false) {
                self.deps.say(why)
            } else {
                today()
            }
        }
    }

    /// The stream to try after `tried`. With none left one may still come: it is waited for while the server is
    /// asked, until `until`.
    private func nextStream(after tried: [OfferRow], until: Date) async -> OfferRow? {
        while tried.count < OfferRules.maxStarts {
            if let row = OfferRules.next(after: tried, in: runnable) {
                looking = false
                return row
            }
            guard asking, visible, deps.now() < until else { break }
            looking = true
            try? await deps.sleep(Self.lookAgain)
            // something else was chosen meanwhile
            if Task.isCancelled { return nil }
        }
        looking = false
        return nil
    }

    /// One start. A live offer in the habit's voice takes a while: the best stream is offered beside it.
    private func run(_ row: OfferRow, _ subject: OfferSubject, byHand: Bool) async -> OfferStartEnd {
        let rows = runnable
        var start = OfferStart(byHand: byHand, voices: OfferRules.voices(rows))
        if row.offer.prepares, row.offer.live, row.offer.habit, let other = rows.first(where: { !$0.offer.prepares }) {
            let voices = start.voices
            start.instead = OfferInstead(offer: other.offer, since: deps.now()) { [weak self] in
                self?.takeInstead(other, subject, voices)
            }
        }
        instead = start.instead
        let end = await deps.run(row, subject, start)
        if !Task.isCancelled { instead = nil }
        return end
    }

    /// «Play online»: drops the waiting start and plays that stream. For now only: not the title's choice.
    private func takeInstead(_ row: OfferRow, _ subject: OfferSubject, _ voices: [String]) {
        let dropped = startTask
        dropped?.cancel()
        looking = false
        instead = nil
        starting = true
        startTask = Task { [weak self] in
            // one run at a time: the dropped one first
            await dropped?.value
            guard let self else { return }
            _ = await self.deps.run(row, subject, OfferStart(byHand: true, voices: voices))
            self.starting = false
        }
    }

    /// A row of the list: it plays, and is the viewer's choice for the title from now on.
    public func pick(_ row: OfferRow) {
        // a press that only waits gives way to the row
        guard !locked, let subject else { return }
        stopWaiting()
        deps.remember(.offer(OfferChoice(row.offer)), subject.target)
        chosen += 1
        starting = true
        startTask = Task { [weak self] in
            guard let self else { return }
            _ = await self.run(row, subject, byHand: true)
            if !Task.isCancelled { self.starting = false }
        }
    }

    /// The viewer chose a way of the menu (or finished its own sheet): that is the title's choice now. Where the
    /// offers have nothing to say (an older server or addon) nothing is stored: «Play» is as it was.
    public func chose(way id: String) {
        stopWaiting()
        guard let subject, !offers.isEmpty || deps.choice(subject.target) != nil else { return }
        deps.remember(.way(id), subject.target)
        chosen += 1
        settle()
    }
}

extension JSONEncoder {
    /// Stable bytes of equal values, for a cache key.
    static var sorted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return encoder
    }
}
