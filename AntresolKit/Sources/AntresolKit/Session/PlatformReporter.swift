import Foundation

/// Tells the server what this app runs on, once per signed-in token.
///
/// A sign-in carries `device.platform` itself. A token signed in before the app said so has none, and
/// the server never offers such a device as a TV, so the app sends `PATCH /api/me/device` for it. The
/// flag is kept per server and profile (`device.platformSent.<serverId>.<userId>`) and is set only when
/// the server took the answer: a server without the call (`404`, `405`), or one that could not be
/// reached, is asked again at the next start, so a server updated later still learns it. A fresh
/// sign-in does not set the flag for the same reason (the server may have been an older one).
/// `@unchecked`: `UserDefaults` is thread-safe but not marked `Sendable` (as `WayDefaults`).
public final class PlatformReporter: @unchecked Sendable {
    private let defaults: UserDefaults
    private let running = Locked<Set<String>>([])

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The `UserDefaults` key of the flag.
    public static func key(serverId: String, userId: Int) -> String {
        "device.platformSent.\(serverId).\(userId)"
    }

    /// Whether the server took the platform for this server and profile.
    public func isReported(serverId: String, userId: Int) -> Bool {
        defaults.bool(forKey: Self.key(serverId: serverId, userId: userId))
    }

    /// Sends the platform when it has not been taken yet and no other call for the same profile is running.
    /// Never throws: a failure only leaves the flag unset. Answers whether the server took it now.
    @discardableResult
    public func reportIfNeeded(client: APIClient, platform: String, serverId: String, userId: Int) async -> Bool {
        let key = Self.key(serverId: serverId, userId: userId)
        guard !defaults.bool(forKey: key) else { return false }
        let started = running.withLock { $0.insert(key).inserted }
        guard started else { return false }
        defer { running.withLock { _ = $0.remove(key) } }
        guard (try? await client.reportPlatform(platform)) == true else { return false }
        defaults.set(true, forKey: key)
        return true
    }
}
