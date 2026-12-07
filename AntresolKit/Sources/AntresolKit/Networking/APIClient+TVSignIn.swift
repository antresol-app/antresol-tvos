import Foundation

// TV sign-in: the admin's «Вход на ТВ» and a Family's adult members. Both open, no auth.
extension APIClient {
    private struct TVSignInBody: Decodable {
        var tvRememberProfiles: Bool
    }

    /// `GET /api/auth/tv-signin`. `404` (a core without the setting) is `.legacy`; any other
    /// failure answers `fallback`, the mode this server named last: only a 404 proves an old core.
    public func tvSignInMode(fallback: TVSignInMode) async -> TVSignInMode {
        do {
            let body: TVSignInBody = try await send(.get, "/api/auth/tv-signin")
            return body.tvRememberProfiles ? .remember : .ask
        } catch let error as APIError where error.statusCode == 404 {
            return .legacy
        } catch {
            return fallback
        }
    }

    /// `GET /api/profiles/{id}/members`: the adult members of the Family `familyId`, with whether
    /// each has a password. `404` for a profile that is no Family.
    public func familyMembers(familyId: Int) async throws -> [FamilySignInMember] {
        try await send(.get, "/api/profiles/\(familyId)/members")
    }
}
