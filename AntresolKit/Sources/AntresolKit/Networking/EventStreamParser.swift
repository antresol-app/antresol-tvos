import Foundation

/// One message of the server's event stream (`GET /api/events`): the name of its `event:` line
/// and the text of its `data:` lines (the server writes JSON there).
public struct ServerEvent: Equatable, Sendable {
    public let type: String
    public let data: Data

    public init(type: String, data: Data) {
        self.type = type
        self.data = data
    }

    /// An addon started, stopped or restarted: what the addons offer is to be asked again.
    /// Never sent to kids.
    public static let addonsChanged = "addons.changed"
    /// A place was sent to this TV («Continue on TV»): `data` is `SendtoEventData`. Only the sessions
    /// of the TV it names get it.
    public static let sendtoOffered = "sendto.offered"
    /// The TV's offer was accepted, declined or replaced: `data` is `SendtoEventData` (the offer's `id`).
    public static let sendtoCleared = "sendto.cleared"

    /// `data` read as `T`; nil when it is not that JSON.
    public func decoded<T: Decodable>(_ type: T.Type = T.self) -> T? {
        try? JSONDecoder().decode(T.self, from: data)
    }
}

/// The data of `sendto.offered` and `sendto.cleared` (`events.Sendto` of the server): the TV's public
/// key and the offer. The server sends an event to the sessions of the TV it names only, so the app
/// need not compare `deviceKey`; it reads the offer from `GET /api/sendto/pending`.
public struct SendtoEventData: Codable, Equatable, Sendable {
    public let deviceKey: String
    public let id: Int

    public init(deviceKey: String, id: Int) {
        self.deviceKey = deviceKey
        self.id = id
    }
}

/// Cuts a byte stream into the lines of an event stream: `\n`, `\r\n` and a lone `\r` end a line, and
/// a blank line comes out as `""` (it ends an event). Foundation's `lines` of `URLSession.AsyncBytes`
/// drops blank lines, so the app cuts its own.
public struct EventLineSplitter: Sendable {
    private var buffer: [UInt8] = []
    private var skipLineFeed = false

    public init() {}

    /// The line the byte ended, if it did.
    public mutating func push(_ byte: UInt8) -> String? {
        if skipLineFeed {
            skipLineFeed = false
            if byte == 0x0A { return nil } // the second half of `\r\n`
        }
        switch byte {
        case 0x0A, 0x0D:
            skipLineFeed = byte == 0x0D
            defer { buffer.removeAll(keepingCapacity: true) }
            return String(decoding: buffer, as: UTF8.self)
        default:
            buffer.append(byte)
            return nil
        }
    }

    /// The lines that `bytes` end (for tests and whole documents).
    public mutating func push<S: Sequence>(_ bytes: S) -> [String] where S.Element == UInt8 {
        bytes.compactMap { push($0) }
    }
}

/// Reads an event stream line by line (the format of server-sent events): `event:` names the next
/// event, `data:` lines are joined with `\n`, a blank line ends the event, a line that starts with `:`
/// is a comment (the server's `: connected` and `: ping`), `retry:` sets the reconnection time in
/// milliseconds, and any other field (`id:`) is ignored. A blank line with no `data:` before it ends
/// nothing. An event without an `event:` line is named `message`.
public struct EventStreamParser: Sendable {
    /// The last valid `retry:` of the stream: the server's own reconnection time, in milliseconds.
    public private(set) var retryMs: Int?
    private var eventName = ""
    private var dataLines: [String] = []

    public init() {}

    /// Feeds one line (without its line end); the event a blank line ends, if there is one.
    public mutating func feed(_ line: String) -> ServerEvent? {
        if line.isEmpty { return dispatch() }
        if line.hasPrefix(":") { return nil }
        let field: Substring
        var value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            value = line[line.index(after: colon)...]
            if value.first == " " { value.removeFirst() }
        } else {
            field = line[...]
            value = ""
        }
        switch field {
        case "event":
            eventName = String(value)
        case "data":
            dataLines.append(String(value))
        case "retry":
            // Digits only, as the format says; anything else keeps the old time.
            if !value.isEmpty, value.allSatisfy({ $0.isASCII && $0.isNumber }), let ms = Int(value) {
                retryMs = ms
            }
        default:
            break
        }
        return nil
    }

    private mutating func dispatch() -> ServerEvent? {
        defer {
            eventName = ""
            dataLines.removeAll()
        }
        guard !dataLines.isEmpty else { return nil }
        let name = eventName.isEmpty ? "message" : eventName
        return ServerEvent(type: name, data: Data(dataLines.joined(separator: "\n").utf8))
    }
}
