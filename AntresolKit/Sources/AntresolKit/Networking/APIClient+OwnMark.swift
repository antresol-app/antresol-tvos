import Foundation

// «Вернуться к своей отметке» (see `OwnMark.swift`): the core's own mark of a library item and an addon's of its
// title.
extension APIClient {
    /// `POST /api/progress/{itemId}/own`: what a Family wrote over this profile's own place in the item (a series or
    /// season: in the whole series) goes back to it. Answers like `GET /api/progress`; 404 when there is no mark.
    @discardableResult
    public func restoreOwnMark(itemId: Int) async throws -> PlaybackProgress {
        try await send(.post, "/api/progress/\(itemId)/own")
    }

    /// `GET x/app/own?kind=&tmdbId=`: this profile's own mark in an addon's title. nil when the addon has no such
    /// route (404, 405: it keeps no marks).
    public func addonOwn(addon: String, target: WayTarget) async throws -> AddonOwnAnswer? {
        let query = [URLQueryItem(name: "kind", value: target.kind), URLQueryItem(name: "tmdbId", value: String(target.tmdbId))]
        do {
            return try await send(.get, try wayPath(addon, "app/own"), query: query)
        } catch let error as APIError where [404, 405].contains(error.statusCode ?? 0) {
            return nil
        }
    }

    /// `POST x/app/own {kind, tmdbId}` → 204: the rows of the title a Family wrote in the addon's history go back to
    /// this profile's own place. 409 («Своего места здесь нет») when there is none: the server's words are the message.
    public func restoreAddonOwn(addon: String, target: WayTarget) async throws {
        struct Body: Encodable {
            var kind: String
            var tmdbId: Int
        }
        try await sendWithoutResponse(.post, try wayPath(addon, "app/own"), json: Body(kind: target.kind, tmdbId: target.tmdbId))
    }

    /// Puts the marks of `back` back: the library's (one `POST /api/progress/{id}/own`) and, beside it, those of
    /// `back.addons` (whose refusals change nothing: they had no mark); or the addon's alone, whose refusal is the
    /// error. Answers what plays now.
    public func returnToOwnMark(_ back: OwnMarkReturn) async throws -> OwnMarkStart {
        guard let start = back.start else { throw APIError.decoding("no own mark") }
        if let itemId = back.libraryItemId, back.library != nil {
            try await restoreOwnMark(itemId: itemId)
            if let target = back.target {
                await withTaskGroup(of: Void.self) { group in
                    for addon in back.addons {
                        group.addTask { try? await self.restoreAddonOwn(addon: addon, target: target) }
                    }
                }
            }
        } else if let addon = back.addon, let target = back.target {
            try await restoreAddonOwn(addon: addon, target: target)
        }
        return start
    }
}
