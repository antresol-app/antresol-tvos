import Foundation

// The server's offers for a title the library lacks (`POST /api/title/{kind}/{tmdbId}/offers`): the ways the
// addons can play it on this device, best first. `way` and `ref` are opaque: they go back into the addon's run.

/// What this device plays, as the server is told when offers are asked. A field left out is unknown: the server
/// never leaves an offer out for it. `dvProfiles` empty: none.
public struct OfferCaps: Encodable, Hashable, Sendable {
    public var videoCodecs: [String]?
    /// The tallest picture worth sending.
    public var maxHeight: Int?
    public var hdr: Bool?
    public var dvProfiles: [Int]?
    /// Whether HEVC in MPEG-TS segments plays (Apple's HLS player takes HEVC only in fMP4).
    public var hevcTS: Bool?

    public init(videoCodecs: [String]? = nil, maxHeight: Int? = nil, hdr: Bool? = nil, dvProfiles: [Int]? = nil, hevcTS: Bool? = nil) {
        self.videoCodecs = videoCodecs
        self.maxHeight = maxHeight
        self.hdr = hdr
        self.dvProfiles = dvProfiles
        self.hevcTS = hevcTS
    }
}

/// The body of the offers call; `season` and `episode` are left out for a movie.
public struct OffersRequest: Encodable, Hashable, Sendable {
    public var caps: OfferCaps
    public var season: Int?
    public var episode: Int?

    public init(caps: OfferCaps, season: Int? = nil, episode: Int? = nil) {
        self.caps = caps
        self.season = season
        self.episode = episode
    }
}

/// One way an addon can play the title, as the server ranked it.
public struct RankedOffer: Decodable, Hashable, Sendable {
    public var addonId: String
    /// The addon's name in the viewer's language.
    public var label: String
    public var way: String
    public var ref: String
    /// The resolution class: 2160, 1440, 1080, 720, 480, or 0 when unknown (`class` on the wire).
    public var resolution: Int
    /// `now` (a stream) or `prepare` (the server has to fetch the title first).
    public var start: String
    public var hdr: Bool
    public var dv: Bool
    public var voice: String
    public var voiceLang: String
    /// `dub`, `multi`, `single` or "".
    public var dub: String
    public var original: Bool
    public var studio: String
    /// A `prepare` offer that plays while it downloads and starts within seconds.
    public var live: Bool
    /// In the series' habitual voice.
    public var habit: Bool

    public init(
        addonId: String, label: String = "", way: String, ref: String, resolution: Int = 0, start: String = "now",
        hdr: Bool = false, dv: Bool = false, voice: String = "", voiceLang: String = "", dub: String = "",
        original: Bool = false, studio: String = "", live: Bool = false, habit: Bool = false
    ) {
        self.addonId = addonId
        self.label = label
        self.way = way
        self.ref = ref
        self.resolution = resolution
        self.start = start
        self.hdr = hdr
        self.dv = dv
        self.voice = voice
        self.voiceLang = voiceLang
        self.dub = dub
        self.original = original
        self.studio = studio
        self.live = live
        self.habit = habit
    }

    private enum CodingKeys: String, CodingKey {
        case addonId, label, way, ref, resolution = "class", start, hdr, dv, voice, voiceLang, dub, original, studio, live, habit
    }

    /// An offer without its addon, way or ref, or with a start this app does not know, does not decode.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        addonId = try c.decode(String.self, forKey: .addonId)
        way = try c.decode(String.self, forKey: .way)
        ref = try c.decode(String.self, forKey: .ref)
        start = try c.decode(String.self, forKey: .start)
        guard AddonID.isValid(addonId), !way.isEmpty, !ref.isEmpty, start == "now" || start == "prepare" else {
            throw DecodingError.dataCorruptedError(forKey: .ref, in: c, debugDescription: "not an offer")
        }
        label = c.value(.label, default: "")
        resolution = c.value(.resolution, default: 0)
        hdr = c.value(.hdr, default: false)
        dv = c.value(.dv, default: false)
        voice = c.value(.voice, default: "")
        voiceLang = c.value(.voiceLang, default: "")
        dub = c.value(.dub, default: "")
        original = c.value(.original, default: false)
        studio = c.value(.studio, default: "")
        live = c.value(.live, default: false)
        habit = c.value(.habit, default: false)
    }

    /// The server has to fetch the title first.
    public var prepares: Bool { start == "prepare" }

    /// «4K HDR», «1080p», «4K Dolby Vision»; "" when neither is known.
    public var quality: String {
        let names = [2160: "4K", 1440: "1440p", 1080: "1080p", 720: "720p", 480: "480p"]
        return [names[resolution], dv ? "Dolby Vision" : hdr ? "HDR" : nil].compactMap { $0 }.joined(separator: " ")
    }

    /// The sound as one key: its name, else what else is said of it.
    var sound: String {
        if !voice.isEmpty { return voice }
        if !studio.isEmpty { return studio }
        return [voiceLang, dub, original ? "original" : ""].filter { !$0.isEmpty }.joined(separator: " ")
    }

    var dynamic: String { dv ? "dv" : hdr ? "hdr" : "" }
}

/// The voice-over the profile goes on with in a series. `here`: an offer is in it (true while an addon still looks).
public struct VoiceHabit: Decodable, Hashable, Sendable {
    public var voice: String
    public var here: Bool

    public init(voice: String, here: Bool) {
        self.voice = voice
        self.here = here
    }

    private enum CodingKeys: String, CodingKey { case voice, here }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        voice = try c.decode(String.self, forKey: .voice)
        here = c.value(.here, default: true)
    }
}

/// The answer of the offers call. `more`: an addon is still looking, ask again. `habit`: absent for a movie, with
/// no habit and on an older server.
public struct OffersAnswer: Decodable, Hashable, Sendable {
    public var offers: [RankedOffer]
    public var more: Bool
    public var habit: VoiceHabit?

    public init(offers: [RankedOffer] = [], more: Bool = false, habit: VoiceHabit? = nil) {
        self.offers = offers
        self.more = more
        self.habit = habit
    }

    private enum CodingKeys: String, CodingKey { case offers, more, habit }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // A malformed offer drops that offer only.
        let entries: [Lenient<RankedOffer>] = c.value(.offers, default: [])
        offers = entries.compactMap(\.value)
        more = c.value(.more, default: false)
        let said: VoiceHabit? = c.optional(.habit)
        habit = said?.voice.isEmpty == false ? said : nil
    }
}

/// The offer the viewer picked by hand, as it is recognised again: a ref may name one episode, so it is the
/// addon, its way, the sound and the picture.
public struct OfferChoice: Codable, Hashable, Sendable {
    public var addonId: String
    public var way: String
    public var sound: String
    public var resolution: Int
    public var dynamic: String

    public init(_ offer: RankedOffer) {
        addonId = offer.addonId
        way = offer.way
        sound = offer.sound
        resolution = offer.resolution
        dynamic = offer.dynamic
    }
}

/// What the profile chose by hand for one title: an offer's row, or a way of the menu (`AddonWay.id`); the last
/// of the two. It wins over the server's ranking. A start the ranking made is never stored.
public enum TitleChoice: Codable, Hashable, Sendable {
    case offer(OfferChoice)
    case way(String)
}

/// The titles' choices kept on this device, per profile; the newest are kept.
public final class TitleChoices: @unchecked Sendable {
    public static let limit = 200

    private struct Entry: Codable {
        var title: String
        var choice: TitleChoice
    }

    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, scope: String) {
        self.defaults = defaults
        key = "antresol.titleChoices.\(scope)"
    }

    private func entries() -> [Entry] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    public func choice(kind: String, tmdbId: Int) -> TitleChoice? {
        entries().last { $0.title == "\(kind):\(tmdbId)" }?.choice
    }

    public func remember(_ choice: TitleChoice, kind: String, tmdbId: Int) {
        let title = "\(kind):\(tmdbId)"
        var all = entries().filter { $0.title != title }
        all.append(Entry(title: title, choice: choice))
        defaults.set(try? JSONEncoder().encode(Array(all.suffix(Self.limit))), forKey: key)
    }
}
