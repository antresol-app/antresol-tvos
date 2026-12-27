import Foundation

// The rules of «Play» over the offers: which rows there are, what a press starts, what is tried after a start
// that failed, and which episode a show's offers are asked for.

/// An offer the page can start: `way` is the addon's way it runs by.
public struct OfferRow: Hashable, Identifiable, Sendable {
    public var offer: RankedOffer
    public var way: AddonWay

    public init(offer: RankedOffer, way: AddonWay) {
        self.offer = offer
        self.way = way
    }

    /// What two rows are told apart by: what a person reads of them. Offers that read the same are one row.
    public var id: String {
        [offer.addonId, String(offer.resolution), offer.dynamic, offer.sound, offer.prepares ? "prepare" : offer.label]
            .joined(separator: "\n")
    }
}

/// What a press of «Play» does.
public enum OfferPlan: Hashable, Sendable {
    case start(OfferRow)
    /// What the page does without offers.
    case today
    /// Something is still asked; the row is what would start now.
    case wait(OfferRow?)

    /// The offer the button names.
    public var row: OfferRow? {
        switch self {
        case .start(let row): return row
        case .wait(let row): return row
        case .today: return nil
        }
    }
}

public enum OfferRules {
    /// The rows the list draws at most.
    public static let maxRows = 6

    /// The offers some way here runs, in the server's order.
    public static func rows(_ offers: [RankedOffer], ways: [AddonWay]) -> [OfferRow] {
        offers.compactMap { offer in
            ways.first { $0.addonId == offer.addonId && $0.way.id == offer.way }.map { OfferRow(offer: offer, way: $0) }
        }
    }

    /// The list's rows: each face once, at most `maxRows`.
    public static func list(_ rows: [OfferRow]) -> [OfferRow] {
        var seen = Set<String>()
        return Array(rows.filter { seen.insert($0.id).inserted }.prefix(maxRows))
    }

    /// An open list that newer offers come to: its rows keep their places (with what is now said of them), new
    /// ones go below, at most `maxRows`.
    public static func addBelow(_ held: [OfferRow], _ newer: [OfferRow]) -> [OfferRow] {
        let now = Dictionary(newer.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let known = Set(held.map(\.id))
        return Array((held.map { now[$0.id] ?? $0 } + newer.filter { !known.contains($0.id) }).prefix(maxRows))
    }

    /// The row of `rows` that is the chosen one: the same picture first, else the same sound of that addon.
    public static func find(_ choice: OfferChoice, in rows: [OfferRow]) -> OfferRow? {
        let same = rows.filter { $0.offer.addonId == choice.addonId && $0.offer.way == choice.way && $0.offer.sound == choice.sound }
        return same.first { $0.offer.resolution == choice.resolution && $0.offer.dynamic == choice.dynamic } ?? same.first
    }

    /// What a press does. A choice by hand wins: the offer picked for the title, or a way picked for it (today's
    /// run of that way). A title already watched in (`started`, nil while that is asked) goes on as before. Else
    /// the best offer. `asking`: an answer may still come or grow.
    public static func plan(rows: [OfferRow], asking: Bool, choice: TitleChoice?, started: Bool?) -> OfferPlan {
        switch choice {
        case .offer(let chosen):
            if let row = find(chosen, in: rows) { return .start(row) }
            return asking ? .wait(nil) : .today
        case .way:
            return .today
        case nil:
            break
        }
        if started == true { return .today }
        // nothing to rank and nothing more to come: nothing to wait for either
        guard let best = rows.first else { return asking ? .wait(nil) : .today }
        if started == nil { return .wait(nil) }
        // a long fetch does not start by itself while a stream may still come
        if best.offer.prepares && asking { return .wait(best) }
        return .start(best)
    }

    /// What an automatic start that failed tries once: the next offer that starts at once.
    public static func fallback(after row: OfferRow, in rows: [OfferRow]) -> OfferRow? {
        guard let at = rows.firstIndex(where: { $0.offer.addonId == row.offer.addonId && $0.offer.ref == row.offer.ref }) else {
            return rows.first { !$0.offer.prepares && $0.offer.ref != row.offer.ref }
        }
        return rows[(at + 1)...].first { !$0.offer.prepares }
    }

    /// One episode of a show's guide, as far as the offers need it.
    public struct Episode: Hashable, Sendable {
        public var season: Int
        public var number: Int
        /// `YYYY-MM-DD`, "" when unknown.
        public var airDate: String
        public var watched: Bool
        public var started: Bool

        public init(season: Int, number: Int, airDate: String, watched: Bool = false, started: Bool = false) {
            self.season = season
            self.number = number
            self.airDate = airDate
            self.watched = watched
            self.started = started
        }
    }

    /// The episode a show's offers are asked for (the first regular one that has aired and is not watched) and
    /// whether the profile has watched in the show already (then «Play» goes on as before). nil: none to ask for.
    public static func episode(of episodes: [Episode], today: String) -> (episode: Episode, seen: Bool)? {
        let regular = episodes.filter { $0.season > 0 }.sorted { ($0.season, $0.number) < ($1.season, $1.number) }
        let seen = regular.contains { $0.watched || $0.started }
        return regular.first { !$0.watched && !$0.airDate.isEmpty && $0.airDate <= today }.map { ($0, seen) }
    }
}
