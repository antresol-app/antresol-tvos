import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Which server answers at the address a token was given for.
public enum ServerIdentity: Equatable, Sendable {
    /// That server.
    case same
    /// Another Antresol server: reinstalled, a new database, another machine.
    case another
    /// Nothing that says which.
    case unknown
}

/// HTTP client for the native `/api` interface of an Antresol server.
///
/// Every request carries `Authorization: Bearer <token>` (once signed in) and
/// `Accept-Language`; JSON bodies carry `Content-Type: application/json`. No
/// `Origin` header is ever sent, so the server's CSRF guard accepts mutations.
public final class APIClient: Sendable {
    public enum Method: String, Sendable {
        case get = "GET", post = "POST", put = "PUT", patch = "PATCH", delete = "DELETE"
    }

    /// Server base URL, e.g. `http://192.168.1.10:8420`.
    public let baseURL: URL
    private let transport: HTTPTransport
    private let state: Locked<State>

    private struct State {
        var token: String?
        var language: String
    }

    public init(baseURL: URL, token: String? = nil, language: String = "en", transport: HTTPTransport = URLSessionTransport()) {
        self.baseURL = baseURL
        self.transport = transport
        self.state = Locked(State(token: token, language: APIClient.normalizeLanguage(language)))
    }

    /// The device token used for `Authorization`.
    public var token: String? {
        get { state.withLock { $0.token } }
        set { state.withLock { $0.token = newValue } }
    }

    /// `en` or `ru`. The server defaults to Russian, so this is always sent.
    public var language: String {
        get { state.withLock { $0.language } }
        set { state.withLock { $0.language = APIClient.normalizeLanguage(newValue) } }
    }

    /// Builders for image, stream and other media URLs on this server.
    public var urls: ServerURLs {
        ServerURLs(baseURL: baseURL)
    }

    /// Headers for requests to this server: Bearer auth plus language.
    /// Components loading arbitrary URLs must use `authorizationHeaders(for:)` instead,
    /// so the token never leaves the server's origin.
    public var authorizationHeaders: [String: String] {
        var headers = ["Accept-Language": language]
        if let token { headers["Authorization"] = "Bearer \(token)" }
        return headers
    }

    /// Headers to attach when another component loads `url` (images, subtitles, comic
    /// pages, HLS). The Bearer token is only sent to this server's origin (scheme, host
    /// and port); any other URL, such as external artwork, gets the language header only.
    public func authorizationHeaders(for url: URL) -> [String: String] {
        isServerURL(url) ? authorizationHeaders : ["Accept-Language": language]
    }

    /// Whether `url` has the same scheme, host and port as `baseURL`.
    public func isServerURL(_ url: URL) -> Bool {
        func port(_ u: URL) -> Int? { u.port ?? (u.scheme?.lowercased() == "https" ? 443 : u.scheme?.lowercased() == "http" ? 80 : nil) }
        return url.scheme?.lowercased() == baseURL.scheme?.lowercased()
            && url.host?.lowercased() == baseURL.host?.lowercased()
            && port(url) == port(baseURL)
    }

    /// Maps a preferred language (e.g. `ru-RU`) to one the server supports.
    public static func normalizeLanguage(_ language: String) -> String {
        language.lowercased().hasPrefix("ru") ? "ru" : "en"
    }

    /// Which server answers at this address, asked about `serverId` before a token is sent
    /// there or its `401` is believed. https proves itself by its certificate; over plain
    /// http `/api/health`, asked without the token, must name that server. This is against
    /// accidents (another device took the address), not an impostor: the id is no secret.
    public func identity(of serverId: String?, timeout: TimeInterval = 5) async -> ServerIdentity {
        await identify(serverId, timeout: timeout).identity
    }

    /// `identity`, with the health answer it was read from (nil when nothing was asked or understood): a move to
    /// another server is made on that one answer, without asking again.
    public func identify(_ serverId: String?, timeout: TimeInterval = 5) async -> (identity: ServerIdentity, health: ServerHealth?) {
        if baseURL.scheme?.lowercased() == "https" { return (.same, nil) }
        guard let serverId, !serverId.isEmpty else { return (.unknown, nil) }
        let anonymous = APIClient(baseURL: baseURL, language: language, transport: transport)
        guard var request = try? anonymous.makeRequest(.get, "/api/health") else { return (.unknown, nil) }
        request.timeoutInterval = timeout
        guard let (data, _) = try? await anonymous.perform(request),
              let health = try? Self.decoder.decode(ServerHealth.self, from: data),
              !health.serverId.isEmpty
        else { return (.unknown, nil) }
        return (health.serverId.lowercased() == serverId.lowercased() ? .same : .another, health)
    }

    /// Whether this address may still be taken for server `serverId` (`identity`).
    public func isServer(_ serverId: String?, timeout: TimeInterval = 5) async -> Bool {
        await identity(of: serverId, timeout: timeout) == .same
    }

    // MARK: - Request plumbing

    /// What this app understands beyond the first App Store build (`X-Vault-Caps`):
    /// `external-audio` lists the audio files beside a video (index 2000+ with their
    /// studio and `src`, cleaned voice-overs) in the item and `/api/play` answers.
    public static let capabilities = "external-audio"

    static let encoder = JSONEncoder()
    static let decoder = JSONDecoder()

    func makeRequest(_ method: Method, _ path: String, query: [URLQueryItem] = [], body: Data? = nil) throws -> URLRequest {
        guard let url = urls.url(path: path, query: query) else {
            throw APIError.invalidURL(path)
        }
        var request = URLRequest(url: url)
        request.httpMethod = method.rawValue
        request.timeoutInterval = 30
        for (name, value) in authorizationHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.capabilities, forHTTPHeaderField: "X-Vault-Caps")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    /// Performs a request and returns the body of a 2xx response.
    func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await perform(request, accepting: [])
    }

    /// Like `perform(_:)`, but the statuses in `accepted` come back as answers instead of
    /// errors (pairing's `410` carries a status in its body).
    func perform(_ request: URLRequest, accepting accepted: Set<Int>) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch let error as APIError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if let urlError = error as? URLError, urlError.code == .cancelled {
                throw CancellationError()
            }
            throw APIError.transport(error.localizedDescription, hostUnreachable: (error as? URLError).map(APIError.isHostUnreachable) ?? false)
        }
        guard (200..<300).contains(response.statusCode) || accepted.contains(response.statusCode) else {
            throw APIClient.error(status: response.statusCode, data: data, response: response)
        }
        return (data, response)
    }

    static func error(status: Int, data: Data, response: HTTPURLResponse) -> APIError {
        // Only the server's own `{"error": …}` is a message: any other body (a proxy's HTML
        // page, a router's "404 page not found") is never shown to the viewer.
        let body = try? decoder.decode(ErrorBody.self, from: data)
        let message = (body?.error).flatMap { $0.isEmpty ? nil : $0 }
        if status == 401 {
            return .unauthorized(message: message)
        }
        let retryAfter = response.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
        return .server(status: status, message: message, code: body?.code, retryAfter: retryAfter)
    }

    func send<Response: Decodable>(
        _ method: Method, _ path: String, query: [URLQueryItem] = [], body: Data? = nil,
        as type: Response.Type = Response.self
    ) async throws -> Response {
        let request = try makeRequest(method, path, query: query, body: body)
        let (data, _) = try await perform(request)
        do {
            return try APIClient.decoder.decode(Response.self, from: data)
        } catch {
            throw APIError.decoding("\(method.rawValue) \(path): \(error)")
        }
    }

    func send<Response: Decodable, Body: Encodable>(
        _ method: Method, _ path: String, query: [URLQueryItem] = [], json body: Body,
        as type: Response.Type = Response.self
    ) async throws -> Response {
        try await send(method, path, query: query, body: try APIClient.encoder.encode(body), as: type)
    }

    func sendWithoutResponse(_ method: Method, _ path: String, query: [URLQueryItem] = [], body: Data? = nil) async throws {
        let request = try makeRequest(method, path, query: query, body: body)
        _ = try await perform(request)
    }

    func sendWithoutResponse<Body: Encodable>(_ method: Method, _ path: String, json body: Body) async throws {
        try await sendWithoutResponse(method, path, body: try APIClient.encoder.encode(body))
    }

    /// Fetches raw bytes of an authenticated server resource (images, subtitles, comic pages).
    public func data(path: String) async throws -> Data {
        let request = try makeRequest(.get, path)
        return try await perform(request).0
    }

    static func paging(limit: Int?, offset: Int?) -> [URLQueryItem] {
        var items: [URLQueryItem] = []
        if let limit { items.append(URLQueryItem(name: "limit", value: String(limit))) }
        if let offset, offset > 0 { items.append(URLQueryItem(name: "offset", value: String(offset))) }
        return items
    }

    /// The page size the web app uses everywhere.
    public static let defaultPageSize = 120
}
