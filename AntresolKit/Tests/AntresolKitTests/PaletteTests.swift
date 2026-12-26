import Foundation
import XCTest

/// The app and the Top Shelf extension draw with the design system's tokens: colours, text sizes, radii and
/// durations are named in `AntresolTV/Design/Theme.swift` (the colours the extension shares in
/// `Shared/Palette.swift`), and nowhere else. A raw one anywhere else fails here.
final class PaletteTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static let folders = ["AntresolTV", "Shared", "TopShelf"]
    private static let tokenFiles: Set<String> = ["AntresolTV/Design/Theme.swift", "Shared/Palette.swift"]

    private static let names = "black|white|gray|red|green|blue|yellow|orange|pink|purple|mint|teal|cyan|indigo|brown"

    /// What a raw value looks like, and what to use instead.
    private static let rules: [(pattern: String, instead: String)] = [
        // `Color.black`, `UIColor.white`
        (#"\b(?:UI|CG)?Color\.(?:"# + names + #")\b"#, "a colour of Theme.Colors"),
        // `.black`, `.red` written as a member of an inferred type (`Theme.Colors.red` has a name before the dot)
        (#"(?<![\w)\]])\.(?:"# + names + #")\b"#, "a colour of Theme.Colors"),
        (#"(?:foregroundStyle|foregroundColor|fill|background|tint)\(\s*\.(?:primary|secondary|tertiary)\b"#, "a label colour of Theme.Colors"),
        // `Color(hex: 0x…)`, `Color(red:…)`, `UIColor(white:…)`, `#colorLiteral`
        (#"\b(?:UI|CG)?Color\(\s*(?:\.sRGB\s*,\s*)?(?:hex|red|white|hue|gray|displayP3Red|srgbRed)\s*:|#colorLiteral"#, "a colour of Theme.Colors"),
        (#"\b0x[0-9A-Fa-f]{6}\b"#, "a colour of Theme"),
        // text sizes: a symbol that is artwork in itself (56 pt and more) is sized where it is drawn
        (#"\.system\(\s*size:\s*(?:[0-9]|[1-4][0-9]|5[0-5])(?![0-9])|\.font\(\s*\.(?:largeTitle|title|title2|title3|headline|subheadline|body|callout|caption|caption2|footnote)\b"#, "a font of Theme.Typography"),
        (#"[cC]ornerRadius(?:\s*[:=]\s*|\()[1-9]"#, "a radius of Theme.Radius"),
        (#"(?:\bduration|\bwithDuration):\s*[0-9]*\.[0-9]"#, "a duration of Theme.Motion"),
    ]

    /// Raw values that are right where they are: the file, the text of the line and why.
    private static let allowed: [(file: String, line: String, reason: String)] = [
        ("AntresolTV/Services/ImagePipeline.swift", "return Color(hue: Double(hue)",
         "colour maths: the tint is the artwork's own average colour"),
    ]

    func testViewsUseTheTokens() throws {
        let rules = try Self.rules.map { (try NSRegularExpression(pattern: $0.pattern), $0.instead) }
        var found: [String] = []
        var used = Set<Int>()
        var files = 0
        for folder in Self.folders {
            let base = Self.root.appendingPathComponent(folder)
            let enumerator = try XCTUnwrap(FileManager.default.enumerator(atPath: base.path), "no \(folder)")
            for case let name as String in enumerator where name.hasSuffix(".swift") {
                let path = "\(folder)/\(name)"
                if Self.tokenFiles.contains(path) { continue }
                files += 1
                let text = try String(contentsOf: base.appendingPathComponent(name), encoding: .utf8)
                for (number, line) in text.components(separatedBy: "\n").enumerated() {
                    if line.trimmingCharacters(in: .whitespaces).hasPrefix("//") { continue }
                    let range = NSRange(line.startIndex..., in: line)
                    guard let rule = rules.first(where: { $0.0.firstMatch(in: line, range: range) != nil }) else { continue }
                    if let entry = Self.allowed.firstIndex(where: { $0.file == path && line.contains($0.line) }) {
                        used.insert(entry)
                    } else {
                        found.append("\(path):\(number + 1) needs \(rule.1): \(line.trimmingCharacters(in: .whitespaces))")
                    }
                }
            }
        }
        XCTAssertGreaterThan(files, 50, "the sources were not found")
        XCTAssertEqual(found.sorted(), [], "raw values outside the token files")
        let stale = Self.allowed.indices.filter { !used.contains($0) }.map { "\(Self.allowed[$0].file): \(Self.allowed[$0].line)" }
        XCTAssertEqual(stale, [], "allowed lines that are no longer there")
    }

    /// The rules catch what they are meant to and let the tokens through.
    func testTheRules() throws {
        let rules = try Self.rules.map { try NSRegularExpression(pattern: $0.pattern) }
        func isRaw(_ line: String) -> Bool {
            rules.contains { $0.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil }
        }
        for line in [
            "Color.black.ignoresSafeArea()", ".shadow(color: .black.opacity(0.4), radius: 6)", "var c = UIColor.white",
            "Color(hex: 0x1C1C1E)", "UIColor(white: 0.92, alpha: 0.4)", "colors: (0xFF375F, 0xFF9F0A)",
            ".foregroundStyle(.secondary)", ".font(.system(size: 28, weight: .bold))", ".font(.headline)",
            "RoundedRectangle(cornerRadius: 10)", "layer.cornerRadius = 10", "UIView.animate(withDuration: 0.25) {",
            "stops: [.init(color: .black, location: 0)]", "view.backgroundColor = .black",
        ] {
            XCTAssertTrue(isRaw(line), line)
        }
        for line in [
            "Theme.Colors.red", ".foregroundStyle(Theme.Colors.label2)", "Color.clear", ".font(Theme.Typography.body)",
            ".font(.system(size: 120, weight: .light))", ".font(.system(size: size * 0.6))", "cornerRadius: Theme.Radius.card",
            "cornerRadius: 0", ".buttonStyle(PillButtonStyle(kind: .primary))", "Duration.seconds(2)",
            "UIColor(cgColor: color).withAlphaComponent(opacity)",
        ] {
            XCTAssertFalse(isRaw(line), line)
        }
    }
}
