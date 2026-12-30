import Foundation

/// «Switch Profile» opened over a live session: the profile it was opened from stays signed
/// in (its token, its client, its shell) until another profile signs in.
public struct ProfileSwitch: Hashable, Sendable {
    /// The signed-in profile the picker was opened over.
    public let from: User

    public init(from: User) {
        self.from = from
    }

    /// Picking `profileId` on the picker: the profile being switched from goes straight back
    /// to its session, with no password asked.
    public func returnsToCurrent(picking profileId: Int) -> Bool {
        profileId == from.id
    }

    /// After `userId` signed in: whether the left profile's token is revoked now. A password
    /// profile's is (a stored token never lets anyone back in without the password); a
    /// passwordless one stays stored for a quick switch back.
    public func revokesLeftToken(signedInAs userId: Int) -> Bool {
        userId != from.id && from.hasPassword
    }
}

/// What a `401` turned out to mean.
public enum SessionCheck: Equatable, Sendable {
    /// Nothing is over: the session stays.
    case kept
    /// The server refused the token: the profile is signed out.
    case expired
    /// Another Antresol server answers at the address: the app joins it anew; the token stays
    /// stored for the server it is for.
    case anotherServer
}

extension APIClient {
    /// A `401` from any endpoint only means «ask `/api/me`»: it says something only when `/api/me`
    /// answers `401` too, and what it says depends on who answers at the address (`identity`).
    /// Any other answer, or no answer, keeps the session.
    public func checkSession(serverId: String) async -> SessionCheck {
        do {
            _ = try await me()
            return .kept
        } catch let error as APIError {
            guard error.statusCode == 401 else { return .kept }
            switch await identity(of: serverId) {
            case .same: return .expired
            case .another: return .anotherServer
            case .unknown: return .kept
            }
        } catch {
            return .kept
        }
    }
}
