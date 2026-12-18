// The title logos of the mock server (`scripts/mock-server.py --logos`): lettering on a transparent background,
// the way the server's logos come. Different shapes on purpose: wide ones (they fit the box by their width) and a
// stacked one (by its height).
//
//     swiftc -O scripts/render-logo-fixtures.swift -o "$TMPDIR/render-logo-fixtures"
//     "$TMPDIR/render-logo-fixtures" scripts/fixtures/logos
//
// Runs on the Mac (AppKit). The PNGs are committed; run this only to change them.
import AppKit

/// Draws on a transparent canvas, then crops to the lettering (plus `margin`), as a logo file is.
func render(_ name: String, size: CGSize, outDir: String, margin: Int = 12, draw: (CGSize) -> Void) throws {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else { fatalError("no bitmap") }
    guard let context = NSGraphicsContext(bitmapImageRep: rep) else { fatalError("no context") }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    NSColor.clear.setFill()
    NSRect(origin: .zero, size: size).fill(using: .copy)
    draw(size)
    NSGraphicsContext.restoreGraphicsState()

    // the box of the pixels that are not clear
    var minX = rep.pixelsWide, minY = rep.pixelsHigh, maxX = 0, maxY = 0
    for y in 0..<rep.pixelsHigh {
        for x in 0..<rep.pixelsWide where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.01 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        }
    }
    guard maxX >= minX else { fatalError("nothing drawn") }
    let x0 = max(0, minX - margin), y0 = max(0, minY - margin)
    let x1 = min(rep.pixelsWide - 1, maxX + margin), y1 = min(rep.pixelsHigh - 1, maxY + margin)
    guard let cropped = rep.cgImage?.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)) else { fatalError("no crop") }
    guard let data = NSBitmapImageRep(cgImage: cropped).representation(using: .png, properties: [:]) else { fatalError("no png") }
    try data.write(to: URL(fileURLWithPath: outDir).appendingPathComponent(name))
}

func font(_ size: CGFloat) -> NSFont {
    NSFont(name: "AvenirNextCondensed-Heavy", size: size) ?? .systemFont(ofSize: size, weight: .black)
}

func text(_ string: String, size: CGFloat, kern: CGFloat, color: NSColor = .white) -> NSAttributedString {
    NSAttributedString(string: string, attributes: [.font: font(size), .foregroundColor: color, .kern: kern])
}

let out = CommandLine.arguments.dropFirst().first ?? "."
let accent = NSColor(srgbRed: 1.0, green: 0.62, blue: 0.04, alpha: 1)

// "BIG BUCK": one wide line with an accent bar under it, about 5:1.
try render("big-buck.png", size: CGSize(width: 1800, height: 500), outDir: out) { size in
    let line = text("BIG BUCK", size: 250, kern: 34)
    let w = line.size().width
    let x = (size.width - w) / 2
    line.draw(at: NSPoint(x: x, y: 175))
    accent.setFill()
    NSBezierPath(roundedRect: NSRect(x: x + 7, y: 150, width: w - 48, height: 22), xRadius: 11, yRadius: 11).fill()
}

// "TEST SHOW": two stacked lines with a small tag line under them, about 2:1.
try render("test-show.png", size: CGSize(width: 1200, height: 700), outDir: out) { size in
    func centred(_ line: NSAttributedString, y: CGFloat) {
        line.draw(at: NSPoint(x: (size.width - line.size().width) / 2, y: y))
    }
    centred(text("A SERIES", size: 54, kern: 30, color: accent), y: 130)
    centred(text("SHOW", size: 150, kern: 36), y: 205)
    centred(text("TEST", size: 150, kern: 36), y: 345)
}

// "HEVC DEMO": one line in teal, about 6:1 (the mock's slow logo).
try render("hevc-demo.png", size: CGSize(width: 2000, height: 400), outDir: out) { size in
    let line = text("HEVC DEMO", size: 200, kern: 20, color: NSColor(srgbRed: 0.35, green: 0.9, blue: 0.8, alpha: 1))
    line.draw(at: NSPoint(x: (size.width - line.size().width) / 2, y: 120))
}
