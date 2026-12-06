import Foundation

// A card of Home that is a title off the library (an addon's «Продолжить», the Family's online places) has no item
// page. Selecting it plays the title where its addon is, with the way «Play» runs: the addon goes on from its
// own record (`quick`), after taking a member's place first when the card is a member's.

/// What selecting an online card does.
public struct OnlineStart: Equatable, Sendable {
    /// The addon that sent the card: the one that plays it on.
    public var addonId: String
    /// What the way is called for: the title, off the library.
    public var target: WayTarget
    /// The Family member whose place the card shows (the Family's «Продолжить»): their place becomes this profile's own
    /// first, so the run goes on from it. Nil: the profile's own record is the place.
    public var adoptFrom: Int?

    public init(addonId: String, target: WayTarget, adoptFrom: Int? = nil) {
        self.addonId = addonId
        self.target = target
        self.adoptFrom = adoptFrom
    }
}

extension Card {
    /// What selecting this card does, or nil when it cannot start by itself (a library card, a followed title no addon
    /// sent): such a card opens its page.
    public var onlineStart: OnlineStart? {
        guard let target = wayTarget, !addonId.isEmpty else { return nil }
        // A member who has not started the title (position 0) has no place to take.
        let from = viewer.flatMap { $0.userId > 0 && $0.positionMs > 0 ? $0.userId : nil }
        return OnlineStart(addonId: addonId, target: target, adoptFrom: from)
    }
}

extension APIClient {
    /// Takes the member's place of `start` as this profile's own (`POST /api/title/{kind}/{tmdbId}/adopt`), when it has
    /// one. A member with no place to continue from any more (404: they finished it, or went elsewhere) is no error:
    /// the run goes on from this profile's own record.
    public func takePlace(of start: OnlineStart) async throws {
        guard let userId = start.adoptFrom else { return }
        do {
            try await adoptTitle(kind: start.target.kind, tmdbId: start.target.tmdbId, userId: userId, addonId: start.addonId)
        } catch let error as APIError where error.statusCode == 404 {
            return
        }
    }
}
