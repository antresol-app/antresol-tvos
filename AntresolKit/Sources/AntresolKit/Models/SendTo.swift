import Foundation

// «Продолжить на TV» (`sendto`): a profile sends the place it is watching to this TV, the TV shows an
// offer, and «Watch» takes the place over as its own profile's (`/api/sendto/*` of the server).

/// The profile that sent an offer.
public struct OfferSender: Decodable, Hashable, Sendable {
    public var id: Int
    public var name: String
    /// The avatar preset (`grad-N`), as `User.avatar`.
    public var avatar: String
    /// The photo's server path, or `""`.
    public var photo: String

    public init(id: Int, name: String, avatar: String = "", photo: String = "") {
        self.id = id
        self.name = name
        self.avatar = avatar
        self.photo = photo
    }

    enum CodingKeys: String, CodingKey { case id, name, avatar, photo }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, default: 0)
        name = c.value(.name, default: "")
        avatar = c.value(.avatar, default: "")
        photo = c.value(.photo, default: "")
    }
}

/// A library title an offer carries: a movie or an episode.
public struct OfferItem: Decodable, Hashable, Sendable {
    public var id: Int

    public init(id: Int) {
        self.id = id
    }
}

/// An addon's title an offer carries: its way and the play-ref of `x/app/run` (the only form of it).
/// The addon's id and the way's id come from the offer; the app never names them itself.
public struct OfferOnline: Decodable, Hashable, Sendable {
    public var addon: String
    public var way: String
    /// `movie` or `series`.
    public var kind: String
    public var tmdbId: Int
    /// nil for a movie (the server sends 0).
    public var season: Int?
    public var episode: Int?
    public var ref: String

    public init(addon: String, way: String, kind: String, tmdbId: Int, season: Int? = nil, episode: Int? = nil, ref: String) {
        self.addon = addon
        self.way = way
        self.kind = kind
        self.tmdbId = tmdbId
        self.season = season
        self.episode = episode
        self.ref = ref
    }

    enum CodingKeys: String, CodingKey { case addon, way, kind, tmdbId, season, episode, ref }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        addon = try c.decode(String.self, forKey: .addon)
        way = c.value(.way, default: "")
        kind = c.value(.kind, default: "movie")
        tmdbId = c.value(.tmdbId, default: 0)
        let season: Int = c.value(.season, default: 0)
        let episode: Int = c.value(.episode, default: 0)
        self.season = season > 0 ? season : nil
        self.episode = episode > 0 ? episode : nil
        ref = try c.decode(String.self, forKey: .ref)
    }

    /// The title (or its episode) as the ways address it.
    public var target: WayTarget {
        WayTarget(kind: kind, tmdbId: tmdbId, season: season, episode: season == nil ? nil : episode, inLibrary: false)
    }

    /// `POST x/app/run` that plays the offer's stream from `startSec`.
    public func runRequest(startSec: Double, maxHeight: Int? = nil) -> WayRunRequest {
        WayRunRequest(way: way, target: target, ref: ref, startSec: startSec, maxHeight: maxHeight)
    }
}

/// The TV's offer (`GET /api/sendto/pending` → `offer`): exactly one of `item` and `online`.
public struct Offer: Decodable, Hashable, Identifiable, Sendable {
    public var id: Int
    public var from: OfferSender
    public var title: String
    public var subtitle: String
    /// Server-relative image path, or `""`.
    public var poster: String
    public var item: OfferItem?
    public var online: OfferOnline?
    public var positionMs: Int
    /// When the server drops it. It sends no `sendto.cleared` then: the app hides it by itself.
    public var expiresAt: Date

    public init(
        id: Int, from: OfferSender, title: String, subtitle: String = "", poster: String = "",
        item: OfferItem? = nil, online: OfferOnline? = nil, positionMs: Int, expiresAt: Date
    ) {
        self.id = id
        self.from = from
        self.title = title
        self.subtitle = subtitle
        self.poster = poster
        self.item = item
        self.online = online
        self.positionMs = positionMs
        self.expiresAt = expiresAt
    }

    enum CodingKeys: String, CodingKey { case id, from, title, subtitle, poster, item, online, positionMs, expiresAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        from = c.value(.from, default: OfferSender(id: 0, name: ""))
        title = c.value(.title, default: "")
        subtitle = c.value(.subtitle, default: "")
        poster = c.value(.poster, default: "")
        item = c.optional(.item)
        online = c.optional(.online)
        positionMs = max(c.value(.positionMs, default: 0), 0)
        guard let expires = Timestamp.parse(c.optional(.expiresAt)) else {
            throw DecodingError.dataCorruptedError(forKey: .expiresAt, in: c, debugDescription: "no expiresAt")
        }
        expiresAt = expires
        guard (item == nil) != (online == nil) else {
            throw DecodingError.dataCorruptedError(forKey: .item, in: c, debugDescription: "an offer carries one of item and online")
        }
    }

    /// Where it starts, in seconds.
    public var startSec: Double { Double(positionMs) / 1000 }
}

/// `GET /api/sendto/pending`'s answer.
struct PendingOffer: Decodable {
    let offer: Offer
}

/// `POST /api/sendto/{id}/accept`'s answer: what to play and from where. The server already wrote a
/// library title's place to the TV's history; an addon's place went to the addon.
public struct AcceptedOffer: Decodable, Hashable, Sendable {
    public var item: OfferItem?
    public var online: OfferOnline?
    public var positionMs: Int

    public init(item: OfferItem? = nil, online: OfferOnline? = nil, positionMs: Int) {
        self.item = item
        self.online = online
        self.positionMs = positionMs
    }

    enum CodingKeys: String, CodingKey { case item, online, positionMs }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        item = c.optional(.item)
        online = c.optional(.online)
        positionMs = max(c.value(.positionMs, default: 0), 0)
        guard (item == nil) != (online == nil) else {
            throw DecodingError.dataCorruptedError(forKey: .item, in: c, debugDescription: "accepted carries one of item and online")
        }
    }

    public var startSec: Double { Double(positionMs) / 1000 }
}
