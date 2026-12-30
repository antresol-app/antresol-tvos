import Foundation
import XCTest

/// Rules of the repository that no compiler checks, read from its files.
final class SourceGuardTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The files under `folder` with the extension, as path (from the root) and lines.
    private func files(_ folder: String, _ extensions: Set<String>) throws -> [(name: String, lines: [String])] {
        let base = Self.root.appendingPathComponent(folder)
        let found = try XCTUnwrap(FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { extensions.contains($0.pathExtension) }
        XCTAssertFalse(found.isEmpty, "\(folder): nothing was read")
        return try found.map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8).components(separatedBy: "\n")) }
    }

    /// An action is code that runs with the workflow's token: a tag can be moved, a commit cannot.
    func testEveryActionIsPinnedByCommit() throws {
        var loose: [String] = []
        for file in try files(".github/workflows", ["yml"]) {
            for line in file.lines where line.trimmingCharacters(in: .whitespaces).hasPrefix("- uses:")
                || line.trimmingCharacters(in: .whitespaces).hasPrefix("uses:") {
                if line.firstMatch(of: #/uses:\s*[^\s@]+@[0-9a-f]{40}(\s|$)/#) == nil {
                    loose.append("\(file.name): \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        XCTAssertEqual(loose, [], "pin by commit, with the version in a comment")
    }

    /// Corner radii are tokens (`Theme.Radius`): no sums of them and no numbers of a view's own.
    func testViewsTakeTheirRadiiFromTheTheme() throws {
        var own: [String] = []
        for folder in ["AntresolTV/Views", "AntresolTV/Design", "AntresolTV/Playback"] {
            for file in try files(folder, ["swift"]) where file.name != "Theme.swift" {
                for (number, line) in file.lines.enumerated()
                // a shadow's blur is not a corner
                where !line.contains("shadowBlurRadius")
                    && line.firstMatch(of: #/Radius\.\w+\s*[-+*\/]|cornerRadius:\s*[1-9]|[Rr]adius(: CGFloat)? = [1-9]/#) != nil {
                    own.append("\(file.name):\(number + 1) \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        XCTAssertEqual(own, [], "name the radius in Theme.Radius")
    }

    /// A UI test waits for a state (`waitForExistence`, a predicate), not for a time. The fixed waits
    /// that are still there may only get fewer.
    func testTheUITestsGetNoNewFixedWaits() throws {
        let ceiling = 534
        let waits = try files("AntresolTVUITests", ["swift"])
            .flatMap(\.lines)
            .reduce(0) { $0 + $1.matches(of: #/\b(?:sleep|usleep|pause)\(/#).count }
        XCTAssertLessThanOrEqual(waits, ceiling, "wait for the state instead; when waits went away, lower the ceiling")
    }

    /// Every path of the server that the kit names is in `docs/API.md`.
    func testTheAPIDocumentNamesEveryPathTheKitCalls() throws {
        let document = try String(contentsOf: Self.root.appendingPathComponent("docs/API.md"), encoding: .utf8)
            .replacingOccurrences(of: #"\{[^}\n]*\}"#, with: "{}", options: .regularExpression)
        var paths = Set<String>()
        for file in try files("AntresolKit/Sources", ["swift"]) {
            for line in file.lines where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                for match in line.matches(of: #/"\/api\//#) {
                    if let path = LocalizationTests.literal(in: line, openingQuoteAt: match.range.lowerBound) { paths.insert(path) }
                }
            }
        }
        XCTAssertGreaterThan(paths.count, 50, "the calls were not found")
        let missing = paths.filter { path in
            // `%` is what a value was; a path that ends in «/» goes on with one
            var pattern = NSRegularExpression.escapedPattern(for: path).replacingOccurrences(of: "%", with: "[^/`\\s?]+")
            if !path.hasSuffix("/") { pattern += "(?=[`\\s?,]|$)" }
            return document.range(of: pattern, options: .regularExpression) == nil
        }
        XCTAssertEqual(missing.sorted(), [], "docs/API.md §15 does not name")
    }
}
