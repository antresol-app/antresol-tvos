import Foundation
import Observation

/// What a catalogue's grid shows: one addon's titles of a kind, by a genre or a sort.
public struct CatalogQuery: Hashable, Sendable {
    public var addonId: String
    public var kind: String
    public var genre: String?
    public var sort: String?

    public init(addonId: String, kind: String, genre: String? = nil, sort: String? = nil) {
        self.addonId = addonId
        self.kind = kind
        self.genre = genre
        self.sort = sort
    }
}

/// The endless grid of a catalogue. Pages are asked for until the screen is full or the cursor ends (with a genre
/// chosen a page may bring a few titles, or none), and are only ever appended, so the focused card stays. A cursor
/// the addon no longer takes (400) starts again from the first page, skipping what is shown.
@MainActor
@Observable
public final class CatalogList {
    public enum State: Equatable, Sendable {
        case loading
        case loaded
        case failed(String)
    }

    public typealias Fetch = (CatalogQuery, _ cursor: String?) async throws -> CatalogPage

    /// How near the end a card must be for more to be asked for, and how many more are asked for: two rows of six.
    public static let ahead = 12
    /// The cards that fill the screen (three rows of six, the third below its edge).
    static let screenful = 18
    /// The most pages with nothing new walked over in a row: more than a whole catalogue of the size at hand takes
    /// (an addon that never ends is not asked for ever).
    static let emptyLimit = 500

    public private(set) var state: State = .loading
    public private(set) var items: [CatalogItem] = []
    public private(set) var isLoadingMore = false

    @ObservationIgnored private var query: CatalogQuery?
    @ObservationIgnored private var cursor: String?
    @ObservationIgnored private var ended = false
    @ObservationIgnored private var seen = Set<String>()
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var walking = false

    public init() {}

    /// Shows `next`. The same query keeps what is shown (the page appearing again).
    public func load(_ next: CatalogQuery, fetch: Fetch, describe: (Error) -> String?) async {
        if next == query, state == .loaded || walking { return }
        generation += 1
        query = next
        cursor = nil
        ended = false
        walking = false
        seen = []
        items = []
        isLoadingMore = false
        state = .loading
        await walk(fetch: fetch, describe: describe)
    }

    /// «Try Again».
    public func retry(fetch: Fetch, describe: (Error) -> String?) async {
        guard case .failed = state else { return }
        state = .loading
        cursor = nil
        ended = false
        await walk(fetch: fetch, describe: describe)
    }

    /// The card `item` has focus or came on screen: near the end, the next page is asked for.
    public func more(after item: CatalogItem, fetch: Fetch, describe: (Error) -> String?) async {
        guard state == .loaded, !ended, !walking,
              let index = items.firstIndex(where: { $0.ref == item.ref }), index >= items.count - Self.ahead else { return }
        await walk(fetch: fetch, describe: describe)
    }

    /// Pages until the screen is full (near the end: two more rows are there) or the cursor ends; what has come is
    /// shown meanwhile.
    private func walk(fetch: Fetch, describe: (Error) -> String?) async {
        guard let query, !walking else { return }
        walking = true
        let mine = generation
        let goal = max(Self.screenful, items.count + Self.ahead)
        isLoadingMore = !items.isEmpty
        var empty = 0
        var restarted = false
        while true {
            do {
                let page = try await fetch(query, cursor)
                guard mine == generation else { return }
                let fresh = page.items.filter { seen.insert($0.ref).inserted }
                items.append(contentsOf: fresh)
                empty = fresh.isEmpty ? empty + 1 : 0
                // an empty page that leads to itself leads nowhere
                let stuck = fresh.isEmpty && page.cursor != nil && page.cursor == cursor
                cursor = page.cursor
                ended = page.cursor == nil || stuck || empty >= Self.emptyLimit
                if ended || items.count >= goal { state = .loaded; break }
                if !items.isEmpty {
                    state = .loaded
                    isLoadingMore = true
                }
            } catch {
                guard mine == generation else { return }
                if cursor != nil, !restarted, (error as? APIError)?.statusCode == 400 {
                    restarted = true
                    cursor = nil
                    continue
                }
                if items.isEmpty {
                    // a cancelled load says nothing: the page's next appearance asks again
                    if let message = describe(error) { state = .failed(message) } else { self.query = nil }
                } else {
                    state = .loaded
                }
                break
            }
        }
        isLoadingMore = false
        walking = false
    }
}
