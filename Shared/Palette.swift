import UIKit

/// The colours that both the app and the Top Shelf extension draw with, as 24-bit RGB values: the
/// extension cannot use `Theme`, which takes these from here.
enum SharedPalette {
    /// A raised system surface (`Theme.Colors.elevated`).
    static let elevated: UInt32 = 0x1C1C1E
    /// The Top Shelf's glyph on a programme without artwork: white 0.92 at 0.4.
    static let placeholderGlyph = UIColor(white: 0.92, alpha: 0.4)

    static func uiColor(_ hex: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
