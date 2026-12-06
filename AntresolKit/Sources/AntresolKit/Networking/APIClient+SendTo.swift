import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The TV's side of «Продолжить на TV» (`/api/sendto`), as the offer coordinator uses it.
public protocol OfferService: Sendable {
    /// The TV's offer; nil when there is none (`204`), or on a server without offers (`404`, `405`).
    func pendingOffer() async throws -> Offer?
    /// «Watch»: what to play and from where. `403`/`409` carry the server's reason.
    func acceptOffer(id: Int) async throws -> AcceptedOffer
    /// «Not now».
    func declineOffer(id: Int) async throws
}

extension APIClient: OfferService {
    /// How long «Watch» may take: an addon's place is handed to the addon first.
    static let acceptOfferTimeout: TimeInterval = 60

    /// `GET /api/sendto/pending` (a TV's session): the offer, or nil for `204`. An older server
    /// without the route (`404`, `405`) has none either.
    public func pendingOffer() async throws -> Offer? {
        let request = try makeRequest(.get, "/api/sendto/pending")
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await perform(request)
        } catch let error as APIError where error.statusCode == 404 || error.statusCode == 405 {
            return nil
        }
        guard response.statusCode != 204, !data.isEmpty else { return nil }
        do {
            return try APIClient.decoder.decode(PendingOffer.self, from: data).offer
        } catch {
            throw APIError.decoding("GET /api/sendto/pending: \(error)")
        }
    }

    /// `POST /api/sendto/{id}/accept`.
    public func acceptOffer(id: Int) async throws -> AcceptedOffer {
        var request = try makeRequest(.post, "/api/sendto/\(id)/accept")
        request.timeoutInterval = Self.acceptOfferTimeout
        let (data, _) = try await perform(request)
        do {
            return try APIClient.decoder.decode(AcceptedOffer.self, from: data)
        } catch {
            throw APIError.decoding("POST /api/sendto/\(id)/accept: \(error)")
        }
    }

    /// `POST /api/sendto/{id}/decline` (`204`).
    public func declineOffer(id: Int) async throws {
        try await sendWithoutResponse(.post, "/api/sendto/\(id)/decline")
    }
}
