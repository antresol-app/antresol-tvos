import Foundation

/// What «Кто смотрит?» knows about the connected server's TV sign-in. It belongs to one server: a new
/// server starts a new context, so nothing of the old server's (its profiles, a Family's members)
/// decides anything on the new one.
public struct TVSignInContext: Equatable, Sendable {
    /// The admin's «Вход на ТВ»; before the server is asked, the mode it named last («Спрашивать»
    /// when it never named one); `legacy` with no server.
    public var mode: TVSignInMode
    /// The server says this TV is away from home (`GET /api/setup`); until it answers, or when asking
    /// fails, the TV counts as away.
    public var isAwayFromHome = true
    /// The profiles «Кто смотрит?» shows.
    public var profiles: [Profile] = []
    /// The adult members of the Family being confirmed.
    public var familyMembers: [FamilySignInMember] = []

    public init(mode: TVSignInMode) {
        self.mode = mode
    }

    /// A fresh context for `serverId` (none: no server).
    public init(serverId: String?, memory: TVProfileMemory) {
        self.init(mode: serverId.map { memory.lastMode(serverId: $0) ?? .ask } ?? .legacy)
    }

    /// A Family's «Enter Password» may take a member's password: it has an adult member with one, and
    /// the TV is at home or the Family has a password of its own (away, the server refuses a member's
    /// password for a Family without one).
    public func offersMemberPassword(for profile: Profile) -> Bool {
        profile.isFamily && familyMembers.contains(where: \.hasPassword) && (profile.hasPassword || !isAwayFromHome)
    }
}

extension PairingState {
    /// The approval, when it is for `target` (any profile when nil). An older core ignores the
    /// binding of a code, so a phone may approve another profile: that one must not sign in here.
    public func approval(boundTo target: Int?) -> (token: String, user: User)? {
        guard case .approved(let token, let user) = self, target == nil || user.id == target else { return nil }
        return (token, user)
    }

    /// As `approval(boundTo:)`; an approval for another profile is revoked with `revoke(token)` (its own
    /// Bearer: the TV keeps nothing of it) before nil is returned.
    public func approval(boundTo target: Int?, revokingOther revoke: (String) async -> Void) async -> (token: String, user: User)? {
        if let approved = approval(boundTo: target) { return approved }
        if case .approved(let token, _) = self { await revoke(token) }
        return nil
    }
}
