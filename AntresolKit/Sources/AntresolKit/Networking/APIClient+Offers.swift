import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// The server's offers for a title off the library.
extension APIClient {
    /// How long one question for the offers is waited for (the server answers within 1.5 s).
    static let offersTimeout: TimeInterval = 10

    /// `POST /api/title/{kind}/{tmdbId}/offers`. An older server answers 404 or 405.
    public func titleOffers(kind: String, tmdbId: Int, _ body: OffersRequest) async throws -> OffersAnswer {
        guard WayTarget(kind: kind, tmdbId: tmdbId, inLibrary: false).isTitle else { throw APIError.invalidURL("offers \(kind)") }
        return try await sendLong(.post, "/api/title/\(kind)/\(tmdbId)/offers", json: body, timeout: Self.offersTimeout)
    }
}
