import Foundation

/// What a TV remembers about its profiles, per server: which profiles signed in and kept a token
/// (`tv.remembered.<serverId>`, only to tidy up when the server goes back to «Спрашивать»), whether
/// the last active profile was a kid's (`tv.lastKid.<serverId>`, kept after «Выйти» and a restart),
/// and the sign-in mode the server named last (`tv.mode.<serverId>`, used when asking it fails).
/// Whether a token is stored is the token store's answer, never this one's.
/// `@unchecked`: `UserDefaults` is thread-safe but not marked `Sendable` (as `PlatformReporter`).
public final class TVProfileMemory: @unchecked Sendable {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private static func rememberedKey(_ serverId: String) -> String { "tv.remembered.\(serverId)" }
    private static func lastKidKey(_ serverId: String) -> String { "tv.lastKid.\(serverId)" }
    private static func modeKey(_ serverId: String) -> String { "tv.mode.\(serverId)" }

    public func remembered(serverId: String) -> Set<Int> {
        Set(defaults.array(forKey: Self.rememberedKey(serverId))?.compactMap { $0 as? Int } ?? [])
    }

    public func remember(_ userId: Int, serverId: String) {
        var ids = remembered(serverId: serverId)
        guard ids.insert(userId).inserted else { return }
        store(ids, serverId: serverId)
    }

    /// Forgets the profile; the last-kid flag stays.
    public func forget(_ userId: Int, serverId: String) {
        var ids = remembered(serverId: serverId)
        guard ids.remove(userId) != nil else { return }
        store(ids, serverId: serverId)
    }

    private func store(_ ids: Set<Int>, serverId: String) {
        defaults.set(ids.sorted(), forKey: Self.rememberedKey(serverId))
    }

    /// Whether the last active profile on this server was a kid's; nil when never recorded.
    public func lastKid(serverId: String) -> Bool? {
        defaults.object(forKey: Self.lastKidKey(serverId)) as? Bool
    }

    public func setLastKid(_ isKid: Bool, serverId: String) {
        defaults.set(isKid, forKey: Self.lastKidKey(serverId))
    }

    /// `user` became the active profile (signed in by password or QR, a session restored at a cold
    /// start, or `/api/me` read again): it keeps a token here, and «from» for the next switch is it.
    public func recordActive(_ user: User, serverId: String) {
        remember(user.id, serverId: serverId)
        setLastKid(user.isKid, serverId: serverId)
    }

    /// Forgets everything about the server (a clean start for UI tests).
    public func reset(serverId: String) {
        for key in [Self.rememberedKey(serverId), Self.lastKidKey(serverId), Self.modeKey(serverId)] {
            defaults.removeObject(forKey: key)
        }
    }

    /// The mode this server named last; nil when it never named one.
    public func lastMode(serverId: String) -> TVSignInMode? {
        defaults.string(forKey: Self.modeKey(serverId)).flatMap(TVSignInMode.init(rawValue:))
    }

    public func setLastMode(_ mode: TVSignInMode, serverId: String) {
        defaults.set(mode.rawValue, forKey: Self.modeKey(serverId))
    }
}
