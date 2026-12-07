import Foundation

// «Семья» watching on its own profile writes into its members' progress. A member then has two places in a
// title: the Family's (where the progress is now, `viaFamily` names whose watching it is) and its own mark from
// before («Вернуться к своей отметке»: `POST /api/progress/{id}/own` puts the own one back). An addon that
// keeps its own history keeps its own mark too (`x/app/own`). And the Family profile's «Продолжить» shows its members'
// own places, each card naming its `viewer`.
//
// The words are the app's; the kit says what a place is made of and what plays after going back.

/// A Family member whose own place a «Продолжить» card of the Family profile shows (`card.viewer`).
public struct CardViewer: Codable, Hashable, Sendable {
    public var userId: Int
    public var name: String
    public var avatar: String
    public var photo: String
    /// Where the member is in the card's movie or episode.
    public var positionMs: Int

    public init(userId: Int, name: String, avatar: String = "", photo: String = "", positionMs: Int = 0) {
        self.userId = userId
        self.name = name
        self.avatar = avatar
        self.photo = photo
        self.positionMs = positionMs
    }

    enum CodingKeys: String, CodingKey { case userId, name, avatar, photo, positionMs }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userId = c.value(.userId, default: 0)
        name = c.value(.name, default: "")
        avatar = c.value(.avatar, default: "")
        photo = c.value(.photo, default: "")
        positionMs = c.value(.positionMs, default: 0)
    }

    /// The card's line: «Anna · 0:43», the name alone at the start.
    public var line: String {
        positionMs > 0 ? "\(name) · \(FamilyMember.clock(seconds: Double(positionMs) / 1000))" : name
    }
}

extension Card {
    /// The line under a «Продолжить» card of the Family profile: the member whose place it is («Anna · 0:43»);
    /// nil for any other card (its context line stays).
    public var viewerLine: String? {
        guard let viewer, !viewer.name.isEmpty else { return nil }
        return viewer.line
    }
}

/// A member's own mark in a library item, as `GET /api/progress/{id}` sends it: a movie's, or the episode (with its
/// numbers) a series or season was left at.
public struct OwnMark: Decodable, Hashable, Sendable {
    public var itemId: Int
    public var season: Int?
    public var episode: Int?
    public var positionMs: Int
    public var played: Bool

    public init(itemId: Int, season: Int? = nil, episode: Int? = nil, positionMs: Int = 0, played: Bool = false) {
        self.itemId = itemId
        self.season = season
        self.episode = episode
        self.positionMs = positionMs
        self.played = played
    }

    enum CodingKeys: String, CodingKey { case itemId, season, episode, positionMs, played }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        itemId = try c.decode(Int.self, forKey: .itemId)
        season = c.optional(.season)
        episode = c.optional(.episode)
        positionMs = c.value(.positionMs, default: 0)
        played = c.value(.played, default: false)
    }

    public var place: OwnPlace {
        OwnPlace(code: episode.map { FamilyCode(season: season ?? 0, episode: $0) }, positionMs: positionMs, played: played)
    }
}

/// The Family whose watching a place comes from.
public struct FamilyRef: Decodable, Hashable, Sendable {
    public var id: Int
    public var name: String

    public init(id: Int, name: String) {
        self.id = id
        self.name = name
    }
}

/// A place in an addon's title (`x/app/own`): the episode (0, 0 for a movie) and the position in it.
public struct AddonPlace: Decodable, Hashable, Sendable {
    public var season: Int
    public var episode: Int
    public var positionMs: Int

    public init(season: Int = 0, episode: Int = 0, positionMs: Int = 0) {
        self.season = season
        self.episode = episode
        self.positionMs = positionMs
    }

    enum CodingKeys: String, CodingKey { case season, episode, positionMs }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        season = c.value(.season, default: 0)
        episode = c.value(.episode, default: 0)
        positionMs = c.value(.positionMs, default: 0)
    }

    public var place: OwnPlace {
        OwnPlace(code: episode > 0 ? FamilyCode(season: season, episode: episode) : nil, positionMs: positionMs, played: false)
    }
}

/// `GET x/app/own`: the profile's own mark in an addon's title (nil: none, or nothing a Family changed), its place
/// now and the name of the Family whose watching wrote it. Nil `viaFamily` does not make the place the profile's
/// own (the name may be unknown): a mark is offered by `own`.
public struct AddonOwnAnswer: Decodable, Hashable, Sendable {
    public var own: AddonPlace?
    public var viaFamily: String?
    public var current: AddonPlace?

    public init(own: AddonPlace? = nil, viaFamily: String? = nil, current: AddonPlace? = nil) {
        self.own = own
        self.viaFamily = viaFamily
        self.current = current
    }

    enum CodingKeys: String, CodingKey { case own, viaFamily, current }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        own = c.optional(.own)
        viaFamily = c.optional(.viaFamily)
        current = c.optional(.current)
    }
}

/// Where an own mark is, in what the words are made of: «С1 Э2 0:43», «0:43» for a movie, «С1 Э2 просмотрено».
public struct OwnPlace: Equatable, Sendable {
    /// The episode; nil for a movie.
    public var code: FamilyCode?
    public var positionMs: Int
    public var played: Bool

    public init(code: FamilyCode?, positionMs: Int, played: Bool) {
        self.code = code
        self.positionMs = positionMs
        self.played = played
    }

    /// The place in words: the episode (`code` names it), then the clock or `watched`.
    public func text(code name: (FamilyCode) -> String, watched: String) -> String {
        let when = played ? watched : FamilyMember.clock(seconds: Double(positionMs) / 1000)
        return [code.map(name) ?? "", when].filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// «Вернуться к своей отметке»: the marks to put back and what plays after.
public struct OwnMarkReturn: Equatable, Sendable {
    /// The library item whose rows go back (`POST /api/progress/{id}/own`; a series': in the whole series), with its
    /// mark. Nil: the addon's mark only.
    public var libraryItemId: Int?
    public var library: OwnMark?
    /// The series a library mark is in: a finished own episode plays the series on from there.
    public var seriesId: Int?
    /// The addons asked to put their own history back too (a library title the addons also play: both have rows a
    /// Family wrote). Their refusals (no mark there: 409) change nothing.
    public var addons: [String]
    /// The addon whose mark is the one offered (a title off the library, or one with no library mark), and its mark.
    public var addon: String?
    public var addonMark: AddonPlace?
    /// What the addons' calls name the title by.
    public var target: WayTarget?
    /// The Family whose place the profile is at now («Продолжить с 12:00 · Семья»), when it is known.
    public var family: String?

    public init(
        libraryItemId: Int? = nil, library: OwnMark? = nil, seriesId: Int? = nil, addons: [String] = [],
        addon: String? = nil, addonMark: AddonPlace? = nil, target: WayTarget? = nil, family: String? = nil
    ) {
        self.libraryItemId = libraryItemId
        self.library = library
        self.seriesId = seriesId
        self.addons = addons
        self.addon = addon
        self.addonMark = addonMark
        self.target = target
        self.family = family
    }

    /// The library's mark of `itemId` (the movie, the episode, or the series of `seriesId`), from its
    /// `GET /api/progress`; nil when there is none to go back to.
    public static func library(_ progress: PlaybackProgress?, itemId: Int, seriesId: Int? = nil) -> OwnMarkReturn? {
        guard let progress, let own = progress.own else { return nil }
        return OwnMarkReturn(libraryItemId: itemId, library: own, seriesId: seriesId, family: progress.viaFamily?.name)
    }

    /// An addon's mark of `target` (`x/app/own`); nil when there is none.
    public static func addon(_ answer: AddonOwnAnswer?, addon: String, target: WayTarget) -> OwnMarkReturn? {
        guard let own = answer?.own else { return nil }
        return OwnMarkReturn(addon: addon, addonMark: own, target: target, family: answer?.viaFamily)
    }

    /// The place the button names: the library's mark, else the addon's.
    public var place: OwnPlace {
        library?.place ?? addonMark?.place ?? OwnPlace(code: nil, positionMs: 0, played: false)
    }
}

/// Why a return to the own mark cannot start.
public enum OwnMarkError: Error, Equatable, Sendable {
    /// The `OwnMarkReturn` holds no mark: it was not made by `OwnMarkReturn.library` / `.addon`, which answer nil then.
    case noMark
}

/// What plays after going back to the own mark.
public enum OwnMarkStart: Equatable, Sendable {
    /// The library item of the mark, from its place (a finished movie: from the start).
    case item(id: Int, positionSec: Double)
    /// The series, from where it resumes now (the own episode was finished: the next one).
    case series(id: Int)
    /// The addon's way, run at once («Сразу» goes on from the own place).
    case way(addon: String)
}

extension OwnMarkReturn {
    /// What plays once the marks are back.
    var start: OwnMarkStart? {
        if let library {
            if !library.played { return .item(id: library.itemId, positionSec: Double(library.positionMs) / 1000) }
            if let seriesId { return .series(id: seriesId) }
            return .item(id: library.itemId, positionSec: 0)
        }
        if let addon { return .way(addon: addon) }
        return nil
    }
}
