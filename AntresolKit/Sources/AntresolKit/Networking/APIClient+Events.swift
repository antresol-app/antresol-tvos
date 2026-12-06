import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension APIClient {
    /// How long a stream may stay silent before the connection is taken as lost. The server writes a
    /// `: ping` every 25 seconds, so this is three beats.
    public static let eventStreamIdleTimeout: TimeInterval = 75

    /// `GET /api/events?lang=` as server-sent events (Bearer only, no `mk`). Made when the stream
    /// connects, so the token and language are the ones of that moment. nil without a token.
    public func eventsRequest() -> URLRequest? {
        guard token != nil, let url = urls.events(language: language) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = Method.get.rawValue
        request.timeoutInterval = Self.eventStreamIdleTimeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        for (name, value) in authorizationHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue(Self.capabilities, forHTTPHeaderField: "X-Vault-Caps")
        return request
    }
}
