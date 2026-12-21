import Foundation

/// Parses and formats the RFC 3339 timestamps used by the server.
///
/// The server emits anything from whole seconds (`2026-11-05T07:58:37Z`) to
/// nanosecond precision (`2026-11-04T20:05:27.617429922Z`). A channel list or a
/// guide window holds thousands of them, so they are read by hand: a formatter
/// per string costs seconds there, and Foundation's parsers differ between
/// Apple platforms and Linux.
public enum Timestamp {
    /// `YYYY-MM-DDTHH:MM:SS`, an optional fraction of any length, then `Z` or an
    /// offset (`+03:00`, `+0300`, `+03`). Anything else is nil.
    public static func parse(_ string: String?) -> Date? {
        guard let string else { return nil }
        var reader = Reader(bytes: string.trimmingCharacters(in: .whitespaces).utf8[...])
        guard let year = reader.number(4), reader.skip("-"),
              let month = reader.number(2), (1...12).contains(month), reader.skip("-"),
              let day = reader.number(2), day >= 1, day <= days(in: month, of: year), reader.skip("T"),
              let hour = reader.number(2), hour < 24, reader.skip(":"),
              let minute = reader.number(2), minute < 60, reader.skip(":"),
              let second = reader.number(2), second < 60
        else { return nil }
        let fraction = reader.skip(".") ? reader.fraction() : 0
        guard let offset = reader.zone(), reader.bytes.isEmpty else { return nil }
        let seconds = daysSince1970(year: year, month: month, day: day) * 86_400
            + hour * 3600 + minute * 60 + second - offset
        return Date(timeIntervalSince1970: TimeInterval(seconds)).addingTimeInterval(fraction)
    }

    private struct Reader {
        var bytes: Substring.UTF8View

        private static func digit(_ byte: UInt8) -> Int? {
            (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) ? Int(byte - UInt8(ascii: "0")) : nil
        }

        mutating func skip(_ character: Unicode.Scalar) -> Bool {
            guard bytes.first == UInt8(ascii: character) else { return false }
            bytes.removeFirst()
            return true
        }

        /// Exactly `count` ASCII digits.
        mutating func number(_ count: Int) -> Int? {
            var value = 0
            for _ in 0..<count {
                guard let first = bytes.first, let digit = Self.digit(first) else { return nil }
                value = value * 10 + digit
                bytes.removeFirst()
            }
            return value
        }

        /// The digits after the point. A `Double` holds no more than the first 15.
        mutating func fraction() -> Double {
            var value = 0
            var scale = 1
            var count = 0
            while let first = bytes.first, let digit = Self.digit(first) {
                if count < 15 {
                    value = value * 10 + digit
                    scale *= 10
                    count += 1
                }
                bytes.removeFirst()
            }
            return Double(value) / Double(scale)
        }

        /// Seconds east of UTC.
        mutating func zone() -> Int? {
            if skip("Z") || skip("z") { return 0 }
            let sign: Int
            if skip("+") {
                sign = 1
            } else if skip("-") {
                sign = -1
            } else {
                return nil
            }
            guard let hours = number(2), hours < 24 else { return nil }
            var minutes = 0
            if skip(":") || !bytes.isEmpty {
                guard let value = number(2), value < 60 else { return nil }
                minutes = value
            }
            return sign * (hours * 3600 + minutes * 60)
        }
    }

    private static func days(in month: Int, of year: Int) -> Int {
        switch month {
        case 2: year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    /// Days from 1970-01-01 in the Gregorian calendar (negative before it).
    private static func daysSince1970(year: Int, month: Int, day: Int) -> Int {
        // Counted in years that start on 1 March, so the leap day is the last one.
        let y = month > 2 ? year : year - 1
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    public static func format(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}
