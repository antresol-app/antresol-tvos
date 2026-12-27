import Foundation
import XCTest
@testable import AntresolKit

/// A clock the test moves by hand: `sleep` waits until `advance` has passed its time.
@MainActor
final class TestClock {
    private(set) var now = Date(timeIntervalSince1970: 1_000_000)
    private var sleepers: [(id: UUID, at: Date, wake: CheckedContinuation<Void, Error>)] = []

    func sleep(_ duration: Duration) async throws {
        let id = UUID()
        let parts = duration.components
        let at = now.addingTimeInterval(Double(parts.seconds) + Double(parts.attoseconds) / 1e18)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { wake.resume(throwing: CancellationError()) } else { sleepers.append((id, at, wake)) }
            }
        } onCancel: {
            Task { @MainActor in self.cancel(id) }
        }
    }

    private func cancel(_ id: UUID) {
        guard let i = sleepers.firstIndex(where: { $0.id == id }) else { return }
        sleepers.remove(at: i).wake.resume(throwing: CancellationError())
    }

    /// Moves on by `seconds`, waking each sleeper at its own time and letting it run.
    func advance(_ seconds: Double) async {
        let end = now.addingTimeInterval(seconds)
        await settle()
        while let next = sleepers.filter({ $0.at <= end }).min(by: { $0.at < $1.at }) {
            now = next.at
            sleepers.removeAll { $0.id == next.id }
            next.wake.resume()
            await settle()
        }
        now = end
        await settle()
    }

    func settle() async {
        for _ in 0..<60 { await Task.yield() }
    }
}

/// The offers' server and the app's side of them, scripted.
@MainActor
final class OfferWorld {
    let clock = TestClock()
    /// One answer for each question, the last one repeated; nil: the call fails (an older server).
    var answers: [OffersAnswer?] = [OffersAnswer()]
    var asked: [OffersRequest] = []
    var askedAt: [Double] = []
    var continueHas = false
    var choices: [TitleChoice] = []
    var runs: [(ref: String, byHand: Bool)] = []
    var voices: [[String]] = []
    var todayWay: String?
    var said: [String?] = []
    var failing = Set<String>()
    /// Starts that answer only after 100 s, unless dropped.
    var slow = Set<String>()
    var insteads: [OfferInstead?] = []
    var dropped: [String] = []
    var stops = false
    var todays = 0
    let start: Date
    let owner = UUID().uuidString

    init() { start = clock.now }

    func deps() -> OfferDependencies {
        OfferDependencies(
            owner: { self.owner },
            caps: { OfferCaps(videoCodecs: ["h264", "hevc"], hevcTS: false) },
            offers: { _, request in
                self.asked.append(request)
                self.askedAt.append((self.clock.now.timeIntervalSince(self.start) * 10).rounded() / 10)
                let answer = self.answers.count > 1 ? self.answers.removeFirst() : self.answers[0]
                guard let answer else { throw APIError.server(status: 404, message: nil, code: nil, retryAfter: nil) }
                return answer
            },
            inContinue: { _ in self.continueHas },
            choice: { _ in self.choices.last },
            remember: { choice, _ in self.choices.append(choice) },
            run: { row, _, start in
                self.runs.append((row.offer.ref, start.byHand))
                self.voices.append(start.voices)
                self.insteads.append(start.instead)
                if self.slow.contains(row.offer.ref) {
                    try? await self.clock.sleep(.seconds(100))
                    if Task.isCancelled {
                        self.dropped.append(row.offer.ref)
                        return .failed(stop: true)
                    }
                }
                return self.failing.contains(row.offer.ref) ? .failed(stop: self.stops, words: "no \(row.offer.ref)") : .started
            },
            todayWay: { _ in self.todayWay },
            say: { self.said.append($0) },
            now: { self.clock.now },
            sleep: { try await self.clock.sleep($0) }
        )
    }

    static let ways = [
        AddonWay(addonId: "alpha", way: AppWay(id: "go", label: "Here", episodes: true)),
        AddonWay(addonId: "beta", way: AppWay(id: "view", label: "Now", episodes: true)),
    ]

    func model(_ subject: OfferSubject? = OfferSubject(target: WayTarget(kind: "movie", tmdbId: 603, inLibrary: false)),
               cache: OfferCache? = nil) -> BestOffer {
        let model = BestOffer(deps: deps(), cache: cache ?? OfferCache())
        model.ways = Self.ways
        model.attach(subject)
        return model
    }

    func press(_ model: BestOffer) {
        model.press { self.todays += 1 }
    }
}

private func offer(_ ref: String, addon: String = "alpha", resolution: Int = 1080, start: String = "now", voice: String = "Dub",
                   label: String = "Source", live: Bool = false, habit: Bool = false) -> RankedOffer {
    RankedOffer(addonId: addon, label: label, way: addon == "alpha" ? "go" : "view", ref: ref, resolution: resolution, start: start,
                voice: voice, live: live, habit: habit)
}

/// The habit's voice as it downloads, and a stream in another one.
private func liveOffers(more: Bool = false, stream: Bool = true) -> OffersAnswer {
    var offers = [offer("live", addon: "beta", start: "prepare", voice: "Mine", live: true, habit: true)]
    if stream { offers.append(offer("stream", voice: "Other")) }
    return OffersAnswer(offers: offers, more: more, habit: VoiceHabit(voice: "Mine", here: true))
}

@MainActor
final class BestOfferTests: XCTestCase {
    func testAsksAfterPointEightThenEveryOneAndAHalfWhileMore() async {
        let world = OfferWorld()
        world.answers = [OffersAnswer(offers: [offer("a")], more: true)]
        let model = world.model()
        await world.clock.advance(0.7)
        XCTAssertEqual(world.askedAt, [])
        await world.clock.advance(3.2)
        XCTAssertEqual(world.askedAt, [0.8, 2.3, 3.8])
        await world.clock.advance(60)
        // at most 20 s of asking, counted from the first question
        XCTAssertEqual(world.askedAt.last!, 20.3, accuracy: 0.01)
        XCTAssertEqual(world.asked.count, 14)
        XCTAssertEqual(model.rows.map(\.offer.ref), ["a"])
    }

    func testAsksOnlyWhileOnScreen() async {
        let world = OfferWorld()
        world.answers = [OffersAnswer(offers: [], more: true)]
        let model = world.model()
        await world.clock.advance(1)
        model.setVisible(false)
        let before = world.asked.count
        await world.clock.advance(30)
        XCTAssertEqual(world.asked.count, before)
        model.setVisible(true)
        await world.clock.advance(1)
        XCTAssertGreaterThan(world.asked.count, before)
    }

    func testAnAnswerIsKeptFiveMinutes() async {
        let world = OfferWorld()
        world.answers = [OffersAnswer(offers: [offer("a")])]
        let cache = OfferCache()
        let first = world.model(cache: cache)
        await world.clock.advance(2)
        XCTAssertEqual(first.rows.count, 1)
        XCTAssertEqual(world.asked.count, 1)
        let again = world.model(cache: cache)
        await world.clock.advance(2)
        XCTAssertEqual(world.asked.count, 1)
        XCTAssertEqual(again.rows.count, 1)
        await world.clock.advance(301)
        let later = world.model(cache: cache)
        await world.clock.advance(2)
        XCTAssertEqual(later.rows.count, 1)
        XCTAssertEqual(world.asked.count, 2)
    }

    func testPlayStartsTheBestOfferAndNamesIt() async {
        let world = OfferWorld()
        world.answers = [OffersAnswer(offers: [offer("a", resolution: 2160), offer("b")])]
        let model = world.model()
        await world.clock.advance(1)
        XCTAssertEqual(model.shown?.offer.ref, "a")
        world.press(model)
        await world.clock.settle()
        XCTAssertEqual(world.runs.map(\.ref), ["a"])
        XCTAssertEqual(world.todays, 0)
        // a start the ranking made is never stored
        XCTAssertEqual(world.choices, [])
    }

    func testAnEarlyPressAsksAtOnceAndTakesTheAnswer() async {
        let world = OfferWorld()
        world.answers = [OffersAnswer(offers: [offer("a")])]
        let model = world.model()
        world.press(model)
        await world.clock.settle()
        XCTAssertEqual(world.askedAt, [0])
        XCTAssertEqual(world.runs.map(\.ref), ["a"])
        XCTAssertFalse(model.busy)
    }

    func testAnEarlyPressWaitsAtMostTwoAndAHalfSecondsForTheStreamBesideALiveStart() async {
        let world = OfferWorld()
        world.continueHas = true
        world.answers = [liveOffers(more: true, stream: false)]
        let model = world.model()
        world.press(model)
        await world.clock.advance(2.4)
        XCTAssertTrue(model.waiting)
        XCTAssertTrue(world.runs.isEmpty)
        await world.clock.advance(0.2)
        XCTAssertFalse(model.waiting)
        XCTAssertFalse(model.searching)
        XCTAssertEqual(world.runs.map(\.ref), ["live"])
        XCTAssertEqual(world.todays, 0)
    }

    func testAFetchIsNotStartedWhileOthersMayStillCome() async {
        let world = OfferWorld()
        world.answers = [
            OffersAnswer(offers: [offer("slow", start: "prepare")], more: true),
            OffersAnswer(offers: [offer("now"), offer("slow", start: "prepare")]),
        ]
        let model = world.model()
        await world.clock.advance(1)
        XCTAssertEqual(model.shown?.offer.ref, "slow")
        world.press(model)
        await world.clock.settle()
        XCTAssertEqual(world.runs.count, 0)
        XCTAssertTrue(model.waiting)
        await world.clock.advance(1.5)
        XCTAssertEqual(world.runs.map(\.ref), ["now"])
    }

    func testAnOlderServerPlaysAsToday() async {
        let world = OfferWorld()
        world.answers = [nil]
        let model = world.model()
        await world.clock.advance(1)
        XCTAssertEqual(model.rows, [])
        XCTAssertNil(model.shown)
        world.press(model)
        XCTAssertEqual(world.todays, 1)
        XCTAssertFalse(model.busy)
        await world.clock.advance(30)
        XCTAssertEqual(world.asked.count, 1)
    }

    func testAnEarlyPressOnAnOlderServerGoesOnAtOnce() async {
        let world = OfferWorld()
        world.answers = [nil]
        let model = world.model()
        world.press(model)
        await world.clock.settle()
        XCTAssertEqual(world.todays, 1)
    }

    func testAnOlderAddonAnswersNothingAndPlaysAsToday() async {
        let world = OfferWorld()
        let model = world.model()
        await world.clock.advance(1)
        world.press(model)
        XCTAssertEqual(world.todays, 1)
        XCTAssertNil(model.shown)
    }

    func testATitleInProgressGoesOnAsToday() async {
        let world = OfferWorld()
        world.continueHas = true
        world.answers = [OffersAnswer(offers: [offer("a")])]
        let model = world.model()
        await world.clock.advance(1)
        XCTAssertNil(model.shown)
        world.press(model)
        XCTAssertEqual(world.todays, 1)
        XCTAssertEqual(model.rows.count, 1)
    }

    func testAFailedAutomaticStartTriesMoreStreamsFourInAllThenToday() async {
        let world = OfferWorld()
        world.answers = [OffersAnswer(offers: [
            offer("a"), offer("fetch", start: "prepare"), offer("b", voice: "B"), offer("c", voice: "C"), offer("d", voice: "D"),
            offer("e", voice: "E"),
        ])]
        world.failing = ["a", "b"]
        let model = world.model()
        await world.clock.advance(1)
        world.press(model)
        await world.clock.settle()
        XCTAssertEqual(world.runs.map(\.ref), ["a", "b", "c"])
        XCTAssertEqual(world.todays, 0)
        world.runs = []
        world.failing = ["a", "b", "c", "d", "e"]
        world.press(model)
        await world.clock.settle()
        // four starts in all, never the one that has to be fetched
        XCTAssertEqual(world.runs.map(\.ref), ["a", "b", "c", "d"])
        XCTAssertFalse(world.runs.contains { $0.byHand })
        XCTAssertEqual(world.todays, 1)
        XCTAssertTrue(world.said.isEmpty)
        XCTAssertFalse(model.busy)
    }

    func testAllFailedAndTodaysRunWouldFetchShowsTheFailure() async {
        let world = OfferWorld()
        // today's way (the remembered one) only has a title to fetch
        world.todayWay = "beta/view"
        world.answers = [OffersAnswer(offers: [offer("a"), offer("fetch", addon: "beta", start: "prepare"), offer("b", voice: "B")])]
        world.failing = ["a", "b"]
        let model = world.model()
        await world.clock.advance(1)
        world.press(model)
        await world.clock.settle()
        XCTAssertEqual(world.runs.map(\.ref), ["a", "b"])
        XCTAssertEqual(world.todays, 0)
        XCTAssertEqual(world.said, ["no a"])
        XCTAssertFalse(model.busy)
    }

    func testABegunTitleWhoseWayHasNoStreamTakesAnotherOnes() async {
        let world = OfferWorld()
        world.continueHas = true
        world.todayWay = "beta/view"
        world.answers = [
            OffersAnswer(offers: [offer("a")], more: true),
            OffersAnswer(offers: [offer("a"), offer("fetch", addon: "beta", start: "prepare")]),
        ]
        let model = world.model()
        await world.clock.advance(1)
        // its way may still offer a stream: the press waits, for a while
        XCTAssertEqual(model.shown?.offer.ref, "a")
        world.press(model)
        await world.clock.settle()
        XCTAssertTrue(model.waiting)
        await world.clock.advance(1.5)
        XCTAssertEqual(world.runs.map(\.ref), ["a"])
        XCTAssertEqual(world.todays, 0)
    }

    func testABegunTitleTakesTheStreamThereIsWhileMoreMayCome() async {
        let world = OfferWorld()
        world.continueHas = true
        world.todayWay = "beta/view"
        world.answers = [OffersAnswer(offers: [offer("a")], more: true)]
        let model = world.model()
        await world.clock.advance(1)
        world.press(model)
        await world.clock.advance(1)
        XCTAssertTrue(world.runs.isEmpty)
        await world.clock.advance(2)
        XCTAssertEqual(world.runs.map(\.ref), ["a"])
        XCTAssertEqual(world.todays, 0)
    }

    private func line(_ model: BestOffer) -> String {
        model.detail(sound: \.voice) { "no \($0)" }
    }

    func testTheHabitualVoiceThatIsNotOfferedIsSaidBeforeTheOneThatPlays() async {
        let world = OfferWorld()
        world.answers = [OffersAnswer(offers: [offer("a", resolution: 2160, voice: "Dub"), offer("b", voice: "B"), offer("c", voice: "B")],
                                      habit: VoiceHabit(voice: "Mine", here: false))]
        let model = world.model()
        await world.clock.advance(1)
        XCTAssertEqual(line(model), "4K · no Mine · Dub")
        // a row picked by hand goes with the voices there were
        model.pick(model.rows[1])
        await world.clock.settle()
        XCTAssertEqual(world.voices, [["Dub", "B"]])
    }

    func testABegunSeriesStillSaysTheVoiceIsNotThere() async {
        let world = OfferWorld()
        world.continueHas = true
        world.answers = [OffersAnswer(offers: [offer("a")], habit: VoiceHabit(voice: "Mine", here: false))]
        let model = world.model()
        await world.clock.advance(1)
        XCTAssertNil(model.shown)
        XCTAssertEqual(line(model), "no Mine")
    }

    func testStreamsThatFailWaitForTheNextOne() async {
        let world = OfferWorld()
        let first = offer("r2", addon: "beta")
        world.answers = [OffersAnswer(offers: [first], more: true), OffersAnswer(offers: [first], more: true),
                         OffersAnswer(offers: [first, offer("late", addon: "beta", voice: "Late")])]
        world.failing = ["r2"]
        let model = world.model()
        await world.clock.advance(1)
        world.press(model)
        await world.clock.settle()
        XCTAssertEqual(world.runs.map(\.ref), ["r2"])
        XCTAssertTrue(model.busy)
        XCTAssertFalse(model.locked)
        await world.clock.advance(5)
        XCTAssertEqual(world.runs.map(\.ref), ["r2", "late"])
        XCTAssertEqual(world.todays, 0)
        XCTAssertTrue(world.said.isEmpty)
        XCTAssertFalse(model.busy)
    }

    func testWhenNoStreamComesTheFailureIsSaidAndTheWayThatOfferedNothingIsNotRun() async {
        let world = OfferWorld()
        let only = OffersAnswer(offers: [offer("r2", addon: "beta")], more: true)
        world.answers = [only, OffersAnswer(offers: only.offers)]
        world.failing = ["r2"]
        let model = world.model()
        await world.clock.advance(1)
        world.press(model)
        await world.clock.advance(5)
        XCTAssertEqual(world.runs.map(\.ref), ["r2"])
        XCTAssertEqual(world.todays, 0)
        XCTAssertEqual(world.said.count, 1)
        XCTAssertFalse(model.busy)

        // four streams failed while more may still come
        let four = OfferWorld()
        four.answers = [OffersAnswer(offers: (1...5).map { offer("s\($0)", addon: "beta") }, more: true)]
        four.failing = ["s1", "s2", "s3", "s4", "s5"]
        let tried = four.model()
        await four.clock.advance(1)
        four.press(tried)
        await four.clock.settle()
        XCTAssertEqual(four.runs.count, 4)
        XCTAssertEqual(four.todays, 0)
        XCTAssertEqual(four.said.count, 1)
    }

    func testLeavingThePageOrARowPickedEndsTheWaitForTheNextStream() async {
        let world = OfferWorld()
        world.answers = [OffersAnswer(offers: [offer("r2", addon: "beta")], more: true)]
        world.failing = ["r2"]
        let model = world.model()
        await world.clock.advance(1)
        world.press(model)
        await world.clock.advance(1)
        model.setVisible(false)
        XCTAssertFalse(model.busy)
        model.setVisible(true)
        await world.clock.advance(30)
        XCTAssertEqual(world.runs.count, 1)
        XCTAssertEqual(world.todays, 0)
        XCTAssertTrue(world.said.isEmpty)

        let other = OfferWorld()
        other.answers = [OffersAnswer(offers: [offer("r2", addon: "beta"), offer("fetch", addon: "beta", start: "prepare")], more: true)]
        other.failing = ["r2"]
        let picked = other.model()
        await other.clock.advance(1)
        other.press(picked)
        await other.clock.advance(1)
        picked.pick(picked.rows[1])
        await other.clock.advance(30)
        XCTAssertEqual(other.runs.map(\.ref), ["r2", "fetch"])
        XCTAssertTrue(other.runs[1].byHand)
        XCTAssertEqual(other.todays, 0)
        XCTAssertTrue(other.said.isEmpty)
        XCTAssertFalse(picked.busy)
    }

    func testPlayOnlineEndsTheWaitForTheNextStream() async {
        let world = OfferWorld()
        world.continueHas = true
        world.answers = [liveOffers(more: true)]
        world.failing = ["live", "stream"]
        let model = world.model()
        await world.clock.advance(1)
        world.press(model)
        await world.clock.settle()
        XCTAssertEqual(world.runs.map(\.ref), ["live", "stream"])
        world.insteads[0]?.start()
        await world.clock.advance(30)
        XCTAssertEqual(world.runs.map(\.ref), ["live", "stream", "stream"])
        XCTAssertTrue(world.runs[2].byHand)
        XCTAssertEqual(world.todays, 0)
        XCTAssertTrue(world.said.isEmpty)
        XCTAssertFalse(model.busy)
    }

    func testAPressHoldsOnForAStreamWhileMoreMayCome() async {
        let world = OfferWorld()
        let nothing = OffersAnswer(offers: [], more: true)
        let fetch = OffersAnswer(offers: [offer("fetch", addon: "beta", start: "prepare")], more: true)
        world.answers = [nothing, nothing, fetch, fetch, fetch, OffersAnswer(offers: [offer("stream"), offer("fetch", addon: "beta", start: "prepare")])]
        let model = world.model()
        await world.clock.advance(1)
        world.press(model)
        await world.clock.advance(2)
        XCTAssertTrue(model.waiting)
        XCTAssertFalse(model.searching)
        await world.clock.advance(1)
        XCTAssertTrue(model.searching)
        XCTAssertTrue(world.runs.isEmpty)
        XCTAssertEqual(world.todays, 0)
        await world.clock.advance(6)
        XCTAssertEqual(world.runs.map(\.ref), ["stream"])
        XCTAssertFalse(model.searching)
        XCTAssertEqual(world.todays, 0)
    }

    func testAHeldPressDoesWhatItWouldWhenNothingMoreComes() async {
        let world = OfferWorld()
        let fetch = OffersAnswer(offers: [offer("fetch", addon: "beta", start: "prepare")], more: true)
        world.answers = [fetch, fetch, fetch, fetch, OffersAnswer(offers: fetch.offers)]
        let model = world.model()
        await world.clock.advance(1)
        world.press(model)
        await world.clock.advance(3)
        XCTAssertTrue(model.searching)
        XCTAssertTrue(world.runs.isEmpty)
        await world.clock.advance(5)
        XCTAssertEqual(world.runs.map(\.ref), ["fetch"])
        XCTAssertFalse(model.searching)
    }

    func testAPressHoldsOnNoLongerThanTheOffersAreAskedFor() async {
        let world = OfferWorld()
        world.answers = [OffersAnswer(offers: [], more: true)]
        let model = world.model()
        await world.clock.advance(1)
        world.press(model)
        for _ in 0..<12 { await world.clock.advance(1.5) }
        XCTAssertTrue(model.searching)
        XCTAssertEqual(world.todays, 0)
        for _ in 0..<3 { await world.clock.advance(1.5) }
        XCTAssertEqual(world.todays, 1)
        XCTAssertFalse(model.waiting)
        XCTAssertFalse(model.searching)
    }

    func testARowPickedOrAWayChosenEndsTheWait() async {
        let world = OfferWorld()
        world.answers = [OffersAnswer(offers: [offer("fetch", addon: "beta", start: "prepare")], more: true)]
        let model = world.model()
        await world.clock.advance(1)
        world.press(model)
        await world.clock.advance(3)
        XCTAssertTrue(model.searching)
        model.pick(model.rows[0])
        await world.clock.settle()
        XCTAssertEqual(world.runs.map(\.ref), ["fetch"])
        XCTAssertTrue(world.runs[0].byHand)
        XCTAssertFalse(model.waiting)
        XCTAssertFalse(model.searching)
        await world.clock.advance(30)
        XCTAssertEqual(world.runs.count, 1)
        XCTAssertEqual(world.todays, 0)

        let other = OfferWorld()
        other.answers = [OffersAnswer(offers: [], more: true)]
        let waiting = other.model()
        await other.clock.advance(1)
        other.press(waiting)
        await other.clock.advance(3)
        waiting.chose(way: "alpha/go")
        XCTAssertFalse(waiting.busy)
        XCTAssertFalse(waiting.searching)
        await other.clock.advance(30)
        XCTAssertEqual(other.todays, 0)
        XCTAssertTrue(other.runs.isEmpty)
    }

    func testALiveOfferInTheHabitsVoiceStartsForABegunTitleTooWithAStreamBesideIt() async {
        let world = OfferWorld()
        world.continueHas = true
        world.answers = [liveOffers()]
        world.slow = ["live"]
        let model = world.model()
        await world.clock.advance(1)
        XCTAssertEqual(model.shown?.offer.ref, "live")
        world.press(model)
        await world.clock.settle()
        XCTAssertEqual(world.runs.map(\.ref), ["live"])
        XCTAssertEqual(model.instead?.offer.ref, "stream")
        XCTAssertEqual(model.instead?.since, world.clock.now)
        XCTAssertTrue(model.busy)
        // nothing switches by itself
        let since = world.clock.now
        await world.clock.advance(30)
        XCTAssertEqual(world.runs.map(\.ref), ["live"])
        XCTAssertEqual(model.instead?.isMain(at: world.clock.now), true)
        XCTAssertEqual(model.instead?.isMain(at: since.addingTimeInterval(24)), false)

        model.instead?.start()
        await world.clock.settle()
        XCTAssertEqual(world.dropped, ["live"])
        XCTAssertEqual(world.runs.map(\.ref), ["live", "stream"])
        XCTAssertTrue(world.runs[1].byHand)
        XCTAssertNil(world.insteads[1])
        XCTAssertNil(model.instead)
        XCTAssertFalse(model.busy)
        XCTAssertEqual(world.todays, 0)
        XCTAssertTrue(world.said.isEmpty)
        // for now only: the title's choice is as it was
        XCTAssertEqual(world.choices, [])
    }

    func testALiveStartThatFailsGoesOnWithTheStreams() async {
        let world = OfferWorld()
        world.continueHas = true
        world.answers = [liveOffers()]
        world.failing = ["live"]
        let model = world.model()
        await world.clock.advance(1)
        world.press(model)
        await world.clock.settle()
        XCTAssertEqual(world.runs.map(\.ref), ["live", "stream"])
        XCTAssertNil(model.instead)
        XCTAssertFalse(model.busy)
    }

    func testALiveOfferWaitsWhileNoStreamIsKnownAndHasNoButtonWithoutOne() async {
        let world = OfferWorld()
        world.continueHas = true
        world.answers = [liveOffers(more: true, stream: false), liveOffers(stream: false)]
        let model = world.model()
        await world.clock.advance(1)
        world.press(model)
        await world.clock.settle()
        XCTAssertTrue(model.waiting)
        XCTAssertTrue(world.runs.isEmpty)
        await world.clock.advance(1.5)
        XCTAssertEqual(world.runs.map(\.ref), ["live"])
        XCTAssertNil(world.insteads[0])
    }

    func testAStreamInTheHabitsVoiceOrAChoiceByHandComesBeforeTheLiveOne() async {
        let world = OfferWorld()
        world.continueHas = true
        world.answers = [OffersAnswer(offers: [
            offer("live", addon: "beta", start: "prepare", voice: "Mine", live: true, habit: true),
            offer("mine", voice: "Mine", habit: true),
        ])]
        let model = world.model()
        await world.clock.advance(1)
        XCTAssertNil(model.shown)
        world.press(model)
        XCTAssertEqual(world.todays, 1)

        let other = OfferWorld()
        other.continueHas = true
        other.choices = [.way("alpha/go")]
        other.answers = [liveOffers()]
        let chosen = other.model()
        await other.clock.advance(1)
        XCTAssertNil(chosen.shown)
        other.press(chosen)
        XCTAssertEqual(other.todays, 1)
        XCTAssertTrue(other.runs.isEmpty)
    }

    func testAHabitThatIsOfferedAddsNothing() async {
        let world = OfferWorld()
        world.answers = [OffersAnswer(offers: [offer("a")], habit: VoiceHabit(voice: "Dub", here: true))]
        let model = world.model()
        await world.clock.advance(1)
        XCTAssertEqual(line(model), "1080p · Dub")
    }

    func testAnErrorTheWholeAppAnswersTriesNothingElse() async {
        let world = OfferWorld()
        world.answers = [OffersAnswer(offers: [offer("a"), offer("b", voice: "B")])]
        world.failing = ["a"]
        world.stops = true
        let model = world.model()
        await world.clock.advance(1)
        world.press(model)
        await world.clock.settle()
        XCTAssertEqual(world.runs.map(\.ref), ["a"])
        XCTAssertEqual(world.todays, 0)
    }

    func testAPickedRowIsRememberedAndItsFailureTriesNothingElse() async {
        let world = OfferWorld()
        world.answers = [OffersAnswer(offers: [offer("a"), offer("b", voice: "B")])]
        world.failing = ["b"]
        let model = world.model()
        await world.clock.advance(1)
        model.pick(model.rows[1])
        await world.clock.settle()
        XCTAssertEqual(world.runs.map(\.ref), ["b"])
        XCTAssertTrue(world.runs[0].byHand)
        XCTAssertEqual(world.todays, 0)
        XCTAssertEqual(world.choices, [.offer(OfferChoice(offer("b", voice: "B")))])
        XCTAssertEqual(model.shown?.offer.ref, "b")
    }

    func testARememberedRowWinsOverTheRankingAndAPlaceInTheTitle() async {
        let world = OfferWorld()
        world.continueHas = true
        world.choices = [.offer(OfferChoice(offer("old-ref", voice: "B")))]
        world.answers = [OffersAnswer(offers: [offer("a"), offer("b", voice: "B")])]
        let model = world.model()
        await world.clock.advance(1)
        world.press(model)
        await world.clock.settle()
        XCTAssertEqual(world.runs.map(\.ref), ["b"])
    }

    func testAWayChosenByHandPlaysAsToday() async {
        let world = OfferWorld()
        world.answers = [OffersAnswer(offers: [offer("a")])]
        let model = world.model()
        await world.clock.advance(1)
        model.chose(way: "beta/view")
        XCTAssertNil(model.shown)
        world.press(model)
        XCTAssertEqual(world.todays, 1)
    }

    func testAChoiceIsNotStoredWhereThereAreNoOffers() async {
        let world = OfferWorld()
        world.answers = [nil]
        let model = world.model()
        await world.clock.advance(1)
        model.chose(way: "beta/view")
        XCTAssertEqual(world.choices, [])
    }

    func testAWaitingPressIsDroppedWhenThePageGoes() async {
        let world = OfferWorld()
        world.answers = [OffersAnswer(offers: [], more: true)]
        let model = world.model()
        world.press(model)
        await world.clock.advance(1)
        model.setVisible(false)
        await world.clock.advance(5)
        XCTAssertEqual(world.todays, 0)
        XCTAssertFalse(model.busy)
    }

    func testAnEpisodesOffersAreAskedForIt() async {
        let world = OfferWorld()
        let title = WayTarget(kind: "series", tmdbId: 5555, inLibrary: false)
        let model = world.model(OfferSubject(target: title.episode(season: 1, episode: 2, inLibrary: false)))
        await world.clock.advance(1)
        XCTAssertNotNil(model.subject)
        XCTAssertEqual(world.asked.first?.season, 1)
        XCTAssertEqual(world.asked.first?.episode, 2)
    }
}

final class OfferRulesTests: XCTestCase {
    private let ways = [
        AddonWay(addonId: "alpha", way: AppWay(id: "go", label: "Here")),
        AddonWay(addonId: "beta", way: AppWay(id: "view", label: "Now")),
    ]

    func testRowsKeepTheServersOrderAndReadOnce() {
        let rows = OfferRules.rows([offer("a"), offer("a2"), offer("x", addon: "gone"), offer("b", addon: "beta")], ways: ways)
        XCTAssertEqual(rows.map(\.offer.ref), ["a", "a2", "b"])
        XCTAssertEqual(OfferRules.list(rows).map(\.offer.ref), ["a", "b"])
        let many = OfferRules.rows((0..<9).map { offer("r\($0)", voice: "v\($0)") }, ways: ways)
        XCTAssertEqual(OfferRules.list(many).count, 6)
    }

    func testNewRowsAreAddedBelowAndNeverReorder() {
        let first = OfferRules.rows([offer("a", resolution: 720), offer("b", resolution: 480)], ways: ways)
        let later = OfferRules.rows(
            [offer("c", resolution: 2160), offer("b2", resolution: 480), offer("a", resolution: 720)], ways: ways)
        XCTAssertEqual(OfferRules.addBelow(first, later).map(\.offer.ref), ["a", "b2", "c"])
    }

    func testTheChosenRowIsFoundByPictureThenBySound() {
        let rows = OfferRules.rows([offer("hd", resolution: 1080), offer("uhd", resolution: 2160)], ways: ways)
        XCTAssertEqual(OfferRules.find(OfferChoice(offer("x", resolution: 2160)), in: rows)?.offer.ref, "uhd")
        XCTAssertEqual(OfferRules.find(OfferChoice(offer("x", resolution: 480)), in: rows)?.offer.ref, "hd")
        XCTAssertNil(OfferRules.find(OfferChoice(offer("x", voice: "Other")), in: rows))
    }

    func testTheShowsEpisodeAndWhetherItWasWatched() {
        func e(_ s: Int, _ n: Int, _ air: String, watched: Bool = false, started: Bool = false) -> OfferRules.Episode {
            OfferRules.Episode(season: s, number: n, airDate: air, watched: watched, started: started)
        }
        let fresh = OfferRules.episode(of: [e(0, 1, "2020-01-01"), e(1, 2, "2020-01-08"), e(1, 1, "2020-01-01")], today: "2026-01-01")
        XCTAssertEqual(fresh?.episode.number, 1)
        XCTAssertEqual(fresh?.seen, false)
        let going = OfferRules.episode(of: [e(1, 1, "2020-01-01", watched: true), e(1, 2, "2020-01-08")], today: "2026-01-01")
        XCTAssertEqual(going?.episode.number, 2)
        XCTAssertEqual(going?.seen, true)
        XCTAssertEqual(OfferRules.episode(of: [e(1, 1, "2020-01-01", started: true)], today: "2026-01-01")?.seen, true)
        XCTAssertNil(OfferRules.episode(of: [e(1, 1, "2030-01-01"), e(1, 2, "")], today: "2026-01-01"))
    }

    func testTheChoicesArePerProfileAndPerTitle() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let mine = TitleChoices(defaults: defaults, scope: "1")
        mine.remember(.way("alpha/go"), kind: "movie", tmdbId: 1)
        mine.remember(.offer(OfferChoice(offer("a"))), kind: "movie", tmdbId: 1)
        XCTAssertEqual(mine.choice(kind: "movie", tmdbId: 1), .offer(OfferChoice(offer("a"))))
        XCTAssertNil(mine.choice(kind: "series", tmdbId: 1))
        XCTAssertNil(TitleChoices(defaults: defaults, scope: "2").choice(kind: "movie", tmdbId: 1))
        for id in 2...(TitleChoices.limit + 1) { mine.remember(.way("x"), kind: "movie", tmdbId: id) }
        XCTAssertNil(mine.choice(kind: "movie", tmdbId: 1))
    }

    func testTheNextStreamIsOfAnAddonThatHasNotFailedWhenItIsAsGood() {
        let rows = OfferRules.rows([
            offer("a", resolution: 2160), offer("a2", resolution: 1080, voice: "v2"), offer("b720", addon: "beta", resolution: 720),
            offer("fetch", addon: "beta", resolution: 2160, start: "prepare"), offer("b", addon: "beta", resolution: 1080),
        ], ways: ways)
        func next(_ tried: [String]) -> String? {
            OfferRules.next(after: rows.filter { tried.contains($0.offer.ref) }, in: rows)?.offer.ref
        }
        XCTAssertEqual(next(["a"]), "b")
        // the other addon's best left is lower than the best one: the best one
        XCTAssertEqual(next(["a", "b"]), "a2")
        XCTAssertEqual(next(["b"]), "a")
        XCTAssertNil(next(["a", "a2", "b", "b720"]))
    }

    func testTheLiveHabitIsTheFirstOfferOnly() {
        let live = offer("live", start: "prepare", live: true, habit: true)
        func pick(_ offers: [RankedOffer]) -> String? { OfferRules.liveHabit(OfferRules.rows(offers, ways: ways))?.offer.ref }
        XCTAssertEqual(pick([live, offer("a")]), "live")
        XCTAssertNil(pick([offer("a"), live]))
        XCTAssertNil(pick([live, offer("mine", habit: true)]))
        XCTAssertNil(pick([offer("slow", start: "prepare", habit: true)]))
        XCTAssertNil(pick([offer("slow", start: "prepare", live: true)]))
        // the habit's voice may still come
        let rows = OfferRules.rows([offer("a")], ways: ways)
        XCTAssertEqual(OfferRules.plan(rows: rows, asking: true, choice: nil, started: true, today: "alpha/go", habitHere: true), .wait(nil))
        XCTAssertEqual(OfferRules.plan(rows: rows, asking: false, choice: nil, started: true, today: "alpha/go", habitHere: true), .today)
    }

    func testLiveAndHabitAreReadAndAnOlderServerSendsNone() throws {
        let json = #"""
        {"offers":[{"addonId":"a","way":"w","ref":"1","start":"prepare","live":true,"habit":true},
                   {"addonId":"a","way":"w","ref":"2","start":"now"}]}
        """#
        let answer = try JSONDecoder().decode(OffersAnswer.self, from: Data(json.utf8))
        XCTAssertEqual(answer.offers.map(\.live), [true, false])
        XCTAssertEqual(answer.offers.map(\.habit), [true, false])
    }

    func testTodaysRunFetchesWhenItsWayHasNoStream() {
        let rows = OfferRules.rows([offer("a"), offer("fetch", addon: "beta", start: "prepare")], ways: ways)
        XCTAssertFalse(OfferRules.todayFetches("alpha/go", rows: rows, asking: false))
        XCTAssertTrue(OfferRules.todayFetches("beta/view", rows: rows, asking: true))
        XCTAssertTrue(OfferRules.todayFetches("beta/view", rows: [], asking: false))
        XCTAssertFalse(OfferRules.todayFetches("beta/view", rows: [], asking: true))
        XCTAssertFalse(OfferRules.todayFetches(nil, rows: rows, asking: false))
    }

    func testTheHabitIsReadAndAnOlderServerSendsNone() throws {
        let answer = try JSONDecoder().decode(OffersAnswer.self, from: Data(#"{"habit":{"voice":"X","here":false}}"#.utf8))
        XCTAssertEqual(answer.habit, VoiceHabit(voice: "X", here: false))
        for json in [#"{}"#, #"{"habit":null}"#, #"{"habit":{"voice":""}}"#, #"{"habit":3}"#] {
            XCTAssertNil(try JSONDecoder().decode(OffersAnswer.self, from: Data(json.utf8)).habit, json)
        }
    }

    func testThePositionSaysAVoicePickedByHand() throws {
        let target = WayTarget(kind: "series", tmdbId: 7, inLibrary: false)
        func sent(byHand: Bool, voices: [String]) throws -> [String: Any] {
            let update = WayProgressUpdate(session: "s", way: "w", target: target, positionMs: 1, durationMs: 9,
                                           byHand: byHand, voices: voices)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(update)) as? [String: Any])
        }
        let picked = try sent(byHand: true, voices: ["A", "B"])
        XCTAssertEqual(picked["byHand"] as? Bool, true)
        XCTAssertEqual(picked["voices"] as? [String], ["A", "B"])
        let own = try sent(byHand: false, voices: [])
        XCTAssertNil(own["byHand"])
        XCTAssertNil(own["voices"])
    }

    func testAVoiceChosenInAnEpisodeIsKeptForItsSeries() async throws {
        let transport = MockTransport { _ in .noContent }
        let client = APIClient(baseURL: URL(string: "http://server.test")!, token: "t", transport: transport)
        try await client.rememberAudio(itemId: 5, TrackChoice(AudioTrack(index: 2001, lang: "rus", title: "Studio", kind: "cleaned")))
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "PUT")
        XCTAssertEqual(request.pathAndQuery, "/api/items/5/track-prefs")
        let audio = try XCTUnwrap(request.bodyJSON?["audio"] as? [String: String])
        XCTAssertEqual(audio, ["lang": "rus", "title": "Studio", "kind": "cleaned"])
    }

    func testTheAnswerDropsOnlyBrokenOffers() throws {
        let json = #"""
        {"more": true, "offers": [
          {"addonId":"alpha","label":"A","way":"go","ref":"r","class":2160,"start":"now","hdr":true,"voice":"Dub","plays":"yes"},
          {"addonId":"alpha","way":"go","ref":"r2","start":"later"},
          {"addonId":"../x","way":"go","ref":"r3","start":"now"},
          {"addonId":"beta","way":"view","ref":"r4","start":"prepare","dv":true}
        ]}
        """#
        let answer = try JSONDecoder().decode(OffersAnswer.self, from: Data(json.utf8))
        XCTAssertTrue(answer.more)
        XCTAssertEqual(answer.offers.map(\.ref), ["r", "r4"])
        XCTAssertEqual(answer.offers.map(\.quality), ["4K HDR", "Dolby Vision"])
        XCTAssertEqual(try JSONDecoder().decode(OffersAnswer.self, from: Data("{}".utf8)), OffersAnswer())
    }

    func testTheOffersCallSendsTheCaps() async throws {
        let transport = MockTransport { _ in .json(#"{"offers":[],"more":false}"#) }
        let client = APIClient(baseURL: URL(string: "http://server.test")!, token: "t", transport: transport)
        let caps = OfferCaps(videoCodecs: ["h264"], maxHeight: 1080, hdr: false, dvProfiles: [], hevcTS: false)
        _ = try await client.titleOffers(kind: "series", tmdbId: 7, OffersRequest(caps: caps, season: 1, episode: 2))
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.pathAndQuery, "/api/title/series/7/offers")
        let body = try XCTUnwrap(request.bodyJSON)
        XCTAssertEqual(body["season"] as? Int, 1)
        let sent = try XCTUnwrap(body["caps"] as? [String: Any])
        XCTAssertEqual(sent["hevcTS"] as? Bool, false)
        XCTAssertEqual(sent["dvProfiles"] as? [Int], [])
    }
}
