import Foundation
import XCTest

/// Search's «Browse» tiles (`Theme.Gradients.browse…`) wear a white title: every colour a gradient runs through
/// holds 3:1 against it, and each section has the colours the web gives it.
final class SearchTileTests: XCTestCase {
    private static let theme = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("AntresolTV/Design/Theme.swift")

    private func tiles() throws -> [String: [UInt32]] {
        let text = try String(contentsOf: Self.theme, encoding: .utf8)
        var out: [String: [UInt32]] = [:]
        for match in text.matches(of: #/static let browse(\w+) = \[([^\]]*)\]/#) {
            out[String(match.1)] = String(match.2).matches(of: #/0x([0-9A-Fa-f]{6})/#).compactMap { UInt32($0.1, radix: 16) }
        }
        return out
    }

    private func luminance(_ hex: UInt32) -> Double {
        let parts = [16, 8, 0].map { shift -> Double in
            let c = Double((hex >> shift) & 0xFF) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]
    }

    func testTheWhiteTitleReadsOnEveryColour() throws {
        // `Theme.Colors.label`, the title's colour
        let title = luminance(0xF5F5F7)
        let all = try tiles()
        XCTAssertEqual(all.count, 3, "the tiles were not read")
        for (name, colours) in all {
            XCTAssertGreaterThanOrEqual(colours.count, 2, name)
            for colour in colours {
                XCTAssertGreaterThanOrEqual(
                    (title + 0.05) / (luminance(colour) + 0.05), 3, "\(name): \(String(format: "#%06X", colour))"
                )
            }
        }
    }

    func testEachSectionHasTheWebsColours() throws {
        let all = try tiles()
        XCTAssertEqual(all["Movies"], [0xFF375F, 0xFF453A]) // pink to red
        XCTAssertEqual(all["Shows"], [0x5E5CE6, 0xBF5AF2]) // indigo to purple
        XCTAssertEqual(all["Music"], [0xBF5AF2, 0xFF375F]) // purple to pink
    }
}
