import Foundation

// An addon's own catalogue of films and shows (`x/app`, optional): the apps show it beside the library as the
// same poster grid. An addon without it says nothing, and the apps then draw no switch.

/// `catalog` of `GET x/app`: the switch's words and the kinds there is a catalogue of.
public struct AppCatalog: Decodable, Hashable, Sendable {
    public var label: String
    /// `movie`, `series`.
    public var kinds: [String]

    public init(label: String, kinds: [String]) {
        self.label = label
        self.kinds = kinds
    }

    private enum CodingKeys: String, CodingKey { case label, kinds }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = try c.decode(String.self, forKey: .label).trimmingCharacters(in: .whitespacesAndNewlines)
        kinds = c.value(.kinds, default: [])
    }
}

/// One addon's catalogue.
public struct AddonCatalogEntry: Hashable, Identifiable, Sendable {
    public let addonId: String
    public let label: String
    public let kinds: [String]

    public init(addonId: String, label: String, kinds: [String]) {
        self.addonId = addonId
        self.label = label
        self.kinds = kinds
    }

    public var id: String { addonId }
}

/// A genre or a sort of a catalogue; the id only goes back to the addon.
public struct CatalogChoice: Decodable, Hashable, Identifiable, Sendable {
    public var id: String
    public var label: String

    public init(id: String, label: String) {
        self.id = id
        self.label = label
    }
}

/// `GET x/app/catalog?kind=`: what the grid can be narrowed by. Every list may be empty; the first sort of a list
/// is its default. `genreSorts` are the sorts that work with a genre chosen.
public struct CatalogFilters: Decodable, Hashable, Sendable {
    public var genres: [CatalogChoice]
    public var sorts: [CatalogChoice]
    public var genreSorts: [CatalogChoice]

    public init(genres: [CatalogChoice] = [], sorts: [CatalogChoice] = [], genreSorts: [CatalogChoice] = []) {
        self.genres = genres
        self.sorts = sorts
        self.genreSorts = genreSorts
    }

    private enum CodingKeys: String, CodingKey { case genres, sorts, genreSorts }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func list(_ key: CodingKeys) -> [CatalogChoice] {
            let entries: [Lenient<CatalogChoice>] = c.value(key, default: [])
            var seen = Set<String>()
            return entries.compactMap(\.value).filter { !$0.label.isEmpty && seen.insert($0.id).inserted }
        }
        genres = list(.genres)
        sorts = list(.sorts)
        genreSorts = list(.genreSorts)
    }

    /// The sorts to offer: with a genre chosen, only those that work with it.
    public func sorts(withGenre genre: String?) -> [CatalogChoice] {
        genre == nil ? sorts : genreSorts
    }
}

/// A title of a catalogue's page. `ref` is opaque; `poster` is a path of this server.
public struct CatalogItem: Decodable, Hashable, Identifiable, Sendable {
    public var ref: String
    public var title: String
    public var year: Int?
    public var poster: String
    public var badges: [String]

    public init(ref: String, title: String, year: Int? = nil, poster: String = "", badges: [String] = []) {
        self.ref = ref
        self.title = title
        self.year = year
        self.poster = poster
        self.badges = badges
    }

    public var id: String { ref }

    private enum CodingKeys: String, CodingKey { case ref, title, year, poster, badges }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ref = try c.decode(String.self, forKey: .ref)
        title = try c.decode(String.self, forKey: .title)
        guard !ref.isEmpty, !title.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .ref, in: c, debugDescription: "not a title")
        }
        let listed: Int? = c.optional(.year)
        year = listed.flatMap { $0 > 0 ? $0 : nil }
        poster = c.value(.poster, default: "")
        badges = c.value(.badges, default: [])
    }
}

/// `GET x/app/catalog/items`: a page. No `cursor`: the end. A page may be short, or empty with a cursor (go on).
public struct CatalogPage: Decodable, Hashable, Sendable {
    public var items: [CatalogItem]
    public var cursor: String?

    public init(items: [CatalogItem] = [], cursor: String? = nil) {
        self.items = items
        self.cursor = cursor
    }

    private enum CodingKeys: String, CodingKey { case items, cursor }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let entries: [Lenient<CatalogItem>] = c.value(.items, default: [])
        items = entries.compactMap(\.value)
        let next: String? = c.optional(.cursor)
        cursor = next.flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// `POST x/app/catalog/open`: the server's title to open, or (no title certainly is this entry) the way whose own
/// steps play it, from a ref.
public enum CatalogOpening: Decodable, Hashable, Sendable {
    case title(tmdbId: Int)
    case way(id: String, ref: String)

    private enum CodingKeys: String, CodingKey { case tmdbId, way, ref }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let id: Int = c.optional(.tmdbId), id > 0 {
            self = .title(tmdbId: id)
            return
        }
        let way = try c.decode(String.self, forKey: .way)
        let ref = try c.decode(String.self, forKey: .ref)
        guard !way.isEmpty, !ref.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .ref, in: c, debugDescription: "nothing to open")
        }
        self = .way(id: way, ref: ref)
    }
}
