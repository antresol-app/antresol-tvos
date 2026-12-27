import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// The addons' own catalogues (`x/app/catalog…`).
extension APIClient {
    /// A catalogue's page may take the addon a while to put together.
    static let catalogTimeout: TimeInterval = 40

    /// `GET x/app/catalog?kind=`.
    public func catalogFilters(addon: String, kind: String) async throws -> CatalogFilters {
        try await send(.get, try wayPath(addon, "app/catalog"), query: [URLQueryItem(name: "kind", value: kind)])
    }

    /// `GET x/app/catalog/items`.
    public func catalogItems(_ query: CatalogQuery, cursor: String?) async throws -> CatalogPage {
        var items = [URLQueryItem(name: "kind", value: query.kind)]
        if let genre = query.genre { items.append(URLQueryItem(name: "genre", value: genre)) }
        if let sort = query.sort { items.append(URLQueryItem(name: "sort", value: sort)) }
        if let cursor { items.append(URLQueryItem(name: "cursor", value: cursor)) }
        var request = try makeRequest(.get, try wayPath(query.addonId, "app/catalog/items"), query: items)
        request.timeoutInterval = Self.catalogTimeout
        let (data, _) = try await perform(request)
        do {
            return try APIClient.decoder.decode(CatalogPage.self, from: data)
        } catch {
            throw APIError.decoding("catalog items: \(error)")
        }
    }

    /// `POST x/app/catalog/open {kind, ref}`.
    public func openCatalogItem(addon: String, kind: String, ref: String) async throws -> CatalogOpening {
        try await sendLong(.post, try wayPath(addon, "app/catalog/open"), json: ["kind": kind, "ref": ref], timeout: Self.catalogTimeout)
    }
}
