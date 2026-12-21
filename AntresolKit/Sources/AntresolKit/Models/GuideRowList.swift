/// What has the guide's focus: a row and, in it, a programme (nil: the row has none). A programme's
/// key is unique in its row only: two external channels of one guide source have the same key for
/// programmes that start at the same instant.
public struct GuideFocus: Hashable, Sendable {
    public var channelId: Int
    public var programKey: String?

    public init(channelId: Int, programKey: String?) {
        self.channelId = channelId
        self.programKey = programKey
    }
}

/// The guide's rows as shown, with each channel's place in them: a focus move finds its row at once,
/// however many channels stand above it.
public struct GuideRowList: Hashable, Sendable {
    public let rows: [ChannelEPG]
    public let ids: [Int]
    private let places: [Int: Int]

    public init(_ rows: [ChannelEPG] = []) {
        self.rows = rows
        ids = rows.map(\.id)
        places = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public func index(ofChannel id: Int) -> Int? {
        places[id]
    }

    /// The row and programme of `focus`; nil when either is no longer there.
    public func locate(_ focus: GuideFocus?) -> (row: Int, program: ChannelProgram?)? {
        guard let focus, let index = places[focus.channelId] else { return nil }
        guard let key = focus.programKey else { return (index, nil) }
        guard let program = rows[index].programs.first(where: { $0.key == key }) else { return nil }
        return (index, program)
    }
}
