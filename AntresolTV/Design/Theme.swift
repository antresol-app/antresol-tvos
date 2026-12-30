import AntresolKit
import SwiftUI

/// Design tokens from docs/design-ref/DESIGN.md, scaled for a 1920x1080 point TV canvas
/// viewed from the couch (type and cards are larger than in the web TV layout).
enum Theme {
    enum Colors {
        static let background = Color.black
        static let raised = Color(hex: 0x121214)
        static let elevated = Color(hex: SharedPalette.elevated)
        static let label = Color(hex: 0xF5F5F7)
        static let label2 = Color(hex: 0xEBEBF5).opacity(0.7)
        static let label3 = Color(hex: 0xEBEBF5).opacity(0.6)
        static let labelInverse = Color.black
        /// The unfilled part of a bar on a white plate.
        static let labelInverse3 = Color.black.opacity(0.25)
        static let accent = Color(hex: 0x0A84FF)
        static let orange = Color(hex: 0xFF9F0A)
        static let green = Color(hex: 0x30D158)
        static let red = Color(hex: 0xFF453A)
        /// The system fills, named as on the web and in the iOS app: fill1 (the strongest) to fill4.
        static let fill1 = Color(hex: 0x787880).opacity(0.36)
        static let fill2 = Color(hex: 0x787880).opacity(0.24)
        static let fill3 = Color(hex: 0x767680).opacity(0.16)
        static let fill4 = Color(hex: 0x767680).opacity(0.10)
        static let hairline = Color.white.opacity(0.12)
        static let glassFill = Color(hex: 0x1C1C20).opacity(0.92)
        static let glassBorder = Color.white.opacity(0.08)
        /// The plate of a focused control (a pill, a row, a guide block, a segment): lit white, which takes
        /// `labelInverse` text.
        static let focusPlate = Color.white
        /// Glass tint of the primary pill (Play) at rest: near-white, like the TV app's.
        static let glassProminentTint = Color.white.opacity(0.94)
        /// A focused but unselected option of a segmented pill.
        static let segmentFocusTint = Color.white.opacity(0.78)
        /// Lyric lines other than the current one, over the artwork colour.
        static let lyricInactive = Color.white.opacity(0.4)
        /// On media (artwork, video): a track, or a tile quieter than the page's fills.
        static let mediaFill = Color.white.opacity(0.22)
        static let mediaFillSubtle = Color.white.opacity(0.12)
        /// A QR code's plate and modules: pure white and black, which every camera reads.
        static let qrBackground = Color.white
        static let qrModule = Color.black
        /// The watched mark's disc, and how far watched artwork is dimmed (at rest, focused).
        static let watchedMarkFill = Color.black.opacity(0.62)
        static let watchedDim: Double = 0.5
        static let watchedDimFocused: Double = 0.15
        /// The small second line under a pill's words (what «Play» starts), against the words.
        static let pillDetail: Double = 0.66
        /// A control that cannot be used now (a pill, a tile of someone without a password).
        static let disabled: Double = 0.45
        /// A dark plate behind text laid over video or artwork (the live player's panels, the
        /// channel number, the TV list's header), and the stronger one under a label or a dimmed page.
        static let scrim = Color.black.opacity(0.35)
        static let scrimStrong = Color.black.opacity(0.55)
        /// The heaviest: under a block of text on a bright picture (the foot of a card, a side panel).
        static let scrimHeavy = Color.black.opacity(0.75)
        /// Around a picture that does not fill the screen: the players' black.
        static let letterbox = Color.black
        /// The black of a mask (only its alpha counts) and of a dimming whose strength is a value of
        /// its own (`watchedDim`).
        static let maskOpaque = Color.black
        static let dim = Color.black
        /// Ink on the white plate of a focused control (`focusPlate`), by strength: a badge's text, its
        /// outline, a ring, a chip and a badge's fill.
        static let plateLabel = Color.black.opacity(0.66)
        static let plateHairline = Color.black.opacity(0.24)
        static let plateRing = Color.black.opacity(0.15)
        static let plateChip = Color.black.opacity(0.1)
        static let plateFill = Color.black.opacity(0.07)
        /// The part of a counting-down pill that has filled.
        static let countdownFill = Color.black.opacity(0.2)
        /// The light rim of a focused card (at rest it is `glassBorder`), and of the facts card under an
        /// item's page, focused and at rest.
        static let focusRim = Color.white.opacity(0.85)
        static let panelRimFocused = Color.white.opacity(0.35)
        static let panelRim = Color.white.opacity(0.06)
        /// Captions where the system's own style says nothing: the text, the plate under it and the
        /// shadow that keeps it legible without one.
        static let captionText = UIColor.white
        static let captionPlate = UIColor.black.withAlphaComponent(0.55)
        static let captionShadow = UIColor.black.withAlphaComponent(0.9)
        /// The two ends of the brand's violet (`Gradients.brand`).
        static let brandDeep = Color(hex: 0x3A1C8C)
        static let brandBright = Color(hex: 0x9B2FC9)
    }

    enum Gradients {
        /// Brand tile gradient, #3a1c8c → #9b2fc9 at 160°.
        static let brand = LinearGradient(
            colors: [Colors.brandDeep, Colors.brandBright],
            startPoint: UnitPoint(x: 0.33, y: 0.03),
            endPoint: UnitPoint(x: 0.67, y: 0.97)
        )

        /// The Browse tiles of Search, top leading to bottom trailing: the web's colours, each 3:1 or more
        /// against the white title.
        static let browseMovies = [Color(hex: 0xFF375F), Color(hex: 0xFF453A)]
        static let browseShows = [Color(hex: 0x5E5CE6), Color(hex: 0xBF5AF2)]
        static let browseMusic = [Color(hex: 0xBF5AF2), Color(hex: 0xFF375F)]

        /// Profile avatar gradient (145°).
        static func avatar(_ preset: AvatarPreset) -> LinearGradient {
            LinearGradient(
                colors: [Color(hex: preset.colors.from), Color(hex: preset.colors.to)],
                startPoint: UnitPoint(x: 0.21, y: 0.09),
                endPoint: UnitPoint(x: 0.79, y: 0.91)
            )
        }

        /// Placeholder artwork for items without an image: a dark two-tone gradient whose
        /// hue is derived from `key` (usually the title), stable across launches.
        static func placeholder(key: String) -> LinearGradient {
            let tint = Theme.tint(for: key)
            return LinearGradient(
                colors: [tint.opacity(0.95), tint.opacity(0.35)],
                startPoint: .top,
                endPoint: .bottom
            )
        }

        // The scrims below are made of `Colors.scrim`, `scrimStrong` and `scrimHeavy`: a darkening over
        // artwork or video gets its stops here, not from a black with an alpha of its own.

        /// Bottom fade used under titles laid over artwork.
        static let scrim = LinearGradient(
            colors: [.clear, Colors.scrimHeavy],
            startPoint: .center,
            endPoint: .bottom
        )

        /// The same fade as a view of its own: a band along a player's bottom edge.
        static let bottomScrim = LinearGradient(
            colors: [.clear, Colors.scrimHeavy],
            startPoint: .top,
            endPoint: .bottom
        )

        /// A dark side behind text at a picture's leading edge: heavy at the edge, light about
        /// halfway, gone by 80 % of the width.
        static let leadingScrim = LinearGradient(
            colors: [Colors.scrimHeavy, Colors.scrim, .clear],
            startPoint: .leading,
            endPoint: UnitPoint(x: 0.8, y: 0.5)
        )

        /// The fade into the page's black along the bottom of a backdrop, from `start` (a share of
        /// its height) down.
        static func pageFade(from start: CGFloat) -> LinearGradient {
            LinearGradient(
                stops: [.init(color: .clear, location: start), .init(color: Colors.background, location: 1)],
                startPoint: .top,
                endPoint: .bottom
            )
        }

        /// The page seen behind a side panel: dimmed, most beside the panel.
        static let sidePanelScrim = LinearGradient(
            colors: [Colors.scrimHeavy, Colors.scrim],
            startPoint: .leading,
            endPoint: .trailing
        )

        /// Behind a list laid over live video: heavy over the list, fading out past its right edge.
        static let listScrim = LinearGradient(
            stops: [
                .init(color: Colors.scrimHeavy, location: 0),
                .init(color: Colors.scrimHeavy, location: 0.75),
                .init(color: .clear, location: 1),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )

        /// Under the text on the lower part of a programme's picture: clear above, black at the foot.
        static let captionScrim = LinearGradient(
            stops: [
                .init(color: .clear, location: 0.3),
                .init(color: Colors.scrimHeavy, location: 0.62),
                .init(color: Colors.background, location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )

        /// The darkening over the blurred cover behind the music player: little over a vivid
        /// cover, more (and from the top) over a calm one.
        static func coverWash(vivid: Bool) -> LinearGradient {
            LinearGradient(
                colors: vivid ? [.clear, Colors.scrim] : [Colors.scrim, Colors.scrimHeavy],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    /// No text is smaller than 23 pt, the least a tvOS screen shows legibly from the sofa.
    enum Typography {
        static let heroTitle = Font.system(size: 84, weight: .bold)
        static let pageTitle = Font.system(size: 64, weight: .bold)
        static let sectionTitle = Font.system(size: 36, weight: .bold)
        static let headline = Font.system(size: 32, weight: .semibold)
        static let body = Font.system(size: 28, weight: .regular)
        static let meta = Font.system(size: 26, weight: .medium)
        static let eyebrow = Font.system(size: 23, weight: .semibold)
        static let cardTitle = Font.system(size: 26, weight: .semibold)
        static let cardMeta = Font.system(size: 25, weight: .regular)
        static let overlayTitle = Font.system(size: 28, weight: .bold)
        static let badge = Font.system(size: 23, weight: .semibold)
        static let button = Font.system(size: 28, weight: .semibold)
        static let segment = Font.system(size: 26, weight: .semibold)
        /// The outlined age rating on the Home hero.
        static let ratingBadge = Font.system(size: 23, weight: .bold)
        /// Synced lyric lines; plain (unsynced) lyrics are a step smaller.
        static let lyricLine = Font.system(size: 64, weight: .bold)
        static let lyricPlainLine = Font.system(size: 52, weight: .bold)
        /// The song title under the artwork on the lyrics page.
        static let lyricsTrackTitle = Font.system(size: 28, weight: .semibold)
        /// The TV sign-in code ("ABC 234"), read off the screen and typed on a phone.
        static let pairingCode = Font.system(size: 96, weight: .bold, design: .rounded).monospacedDigit()
        /// A channel's name in the TV tab's list (the guide's rows are a step smaller), and the second line
        /// of the list's row: what is on now.
        static let rowTitle = Font.system(size: 28, weight: .semibold)
        static let rowTitleCompact = Font.system(size: 26, weight: .semibold)
        static let rowSubtitle = Font.system(size: 24, weight: .regular)
        /// The song title at the head of the music player's page.
        static let nowPlayingTitle = Font.system(size: 44, weight: .bold)
        /// The channel number on the live banner, and the one typed on the number pad.
        static let bannerNumber = Font.system(size: 76, weight: .semibold)
        static let numberEntry = Font.system(size: 88, weight: .bold, design: .rounded)
        /// "Antresol" on the splash screen.
        static let wordmark = Font.system(size: 76, weight: .bold)

        /// SF Symbols beside text, one size per step; a mark that has to be heavier (a check, a chevron)
        /// takes `.weight(.bold)`. Symbols that are artwork in themselves (an empty state's, 56 pt and
        /// more) are sized where they are drawn.
        static let glyphSmall = Font.system(size: 18, weight: .semibold)
        static let glyphMedium = Font.system(size: 22, weight: .semibold)
        static let glyphLarge = Font.system(size: 26, weight: .semibold)
        static let glyphXLarge = Font.system(size: 30, weight: .semibold)

        static func avatarInitial(size: CGFloat) -> Font {
            .system(size: size * 0.44, weight: .semibold, design: .rounded)
        }
    }

    enum Radius {
        static let card: CGFloat = 12
        static let control: CGFloat = 12
        static let sheet: CGFloat = 20
        static let badge: CGFloat = 6
        static let ratingBadge: CGFloat = 4
        /// The small cover in a track's row, and in the queue.
        static let thumbnail: CGFloat = 8
        /// A programme's picture in the TV tab's list.
        static let still: CGFloat = 10
        /// The plate under a line of captions.
        static let caption: CGFloat = 10
        /// The cover on the lyrics page, and the larger one of the player's page.
        static let lyricsCover: CGFloat = 14
        static let playerCover: CGFloat = 16
        /// The TV tab's channel panel and the card beside it.
        static let panel: CGFloat = 36
        /// Over a live picture: the number pad and the channel list, and the smaller menus.
        static let overlayPanel: CGFloat = 32
        static let overlayMenu: CGFloat = 28
        /// The outline around a remote key's name in a hint.
        static let keycap: CGFloat = 12
    }

    enum Layout {
        /// Horizontal inset of page content (tvOS safe area is 80 pt).
        static let margin: CGFloat = 80
        static let shelfSpacing: CGFloat = 64
        static let cardSpacing: CGFloat = 40
        static let posterWidth: CGFloat = 240
        static let squareWidth: CGFloat = 300
        static let wideWidth: CGFloat = 500
        static let heroHeight: CGFloat = 1080
        /// The text column of the Home hero (title, meta, description, buttons).
        static let heroColumnWidth: CGFloat = 1100
        /// The widest a page header's title is set (a name longer than this wraps).
        static let detailTitleWidth: CGFloat = 1400
        /// How far the row under the Home hero rises into it.
        static let heroOverlap: CGFloat = 260
        /// Distance from the hero's bottom edge to its buttons, and to its page dots.
        static let heroContentInset: CGFloat = 285
        static let heroDotsInset: CGFloat = 225
        /// The hero's round icon buttons (watchlist, details, next).
        static let heroCircleButton: CGFloat = 76
        /// Lyrics page: the left column, its artwork and the space between lyric lines.
        static let lyricsColumnWidth: CGFloat = 560
        static let lyricsArtwork: CGFloat = 420
        static let lyricLineSpacing: CGFloat = 40
        /// Height of the artwork header on detail pages.
        static let detailHeaderHeight: CGFloat = 900
        /// Episode cards on a series page.
        static let episodeWidth: CGFloat = 420
        /// Poster grid cell width; six columns fit the 1760 pt content width.
        static let gridPosterWidth: CGFloat = 248
        static let gridRowSpacing: CGFloat = 60
        /// Width between the page margins (1920 - 2 x 80).
        static let contentWidth: CGFloat = 1760
        /// Square cover grid cell; five columns fill the content width.
        static let gridSquareWidth: CGFloat = 316
        static let gridSquareSpacing: CGFloat = 45
        /// Inner padding of list rows (tracks, queue). A panel's list is outdented by it
        /// (`listRowOutdent`) so the row text lines up with the panel's headings; a full page's list
        /// is not: its rows' content sits this far inside the page's headings.
        static let listRowInset: CGFloat = 28
        /// Above a section's controls when the sidebar's chip stands in for the title.
        static let untitledHeaderTop: CGFloat = 24
        /// Search's «Browse» tiles.
        static let browseTileWidth: CGFloat = 262
        static let browseTileHeight: CGFloat = 160
        static let browseTileSpacing: CGFloat = 32
        /// The list of a title's offers: its width, the tick's column and the picture's («4K Dolby Vision»).
        static let offerListWidth: CGFloat = 1300
        static let offerCheck: CGFloat = 40
        static let offerQuality: CGFloat = 280
        /// The widest the second line under «Play» is set.
        static let pillDetailWidth: CGFloat = 520
        /// The watched mark in the middle of a card's artwork: a disc a quarter of the tile's width,
        /// 52 to 88 pt, with the eye at about half of it.
        static let watchedMarkShare: CGFloat = 0.24
        static let watchedMarkMin: CGFloat = 52
        static let watchedMarkMax: CGFloat = 88
        static let watchedMarkSymbol: CGFloat = 0.5
    }

    enum Motion {
        /// cubic-bezier(.22, 1, .36, 1)
        static let easeOut = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.26)
        static let slowEaseOut = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.6)
        /// How far a focused control grows. The scale suits the size: a pill or a round button
        /// is small and grows most, a card or a guide block a little less, a row least (it is as
        /// wide as the page).
        enum Focus {
            static let pill: CGFloat = 1.07
            /// A profile's avatar on the picker.
            static let tile: CGFloat = 1.1
            static let card: CGFloat = 1.04
            /// A programme block in the guide.
            static let block: CGFloat = 1.04
            /// A settings or list row, and the TV channel list's row.
            static let row: CGFloat = 1.02
            static let channelRow: CGFloat = 1.015
        }

        /// How far a pressed control shrinks.
        enum Press {
            static let circle: CGFloat = 0.95
            static let control: CGFloat = 0.97
            static let block: CGFloat = 0.98
            static let row: CGFloat = 0.99
        }

        /// Seconds the captions take to move out of the way of the transport bar.
        static let captionShift = 0.25

        /// A panel or a notice sliding in from `edge`; only a fade with Reduce Motion on.
        static func slide(from edge: Edge, reduceMotion: Bool) -> AnyTransition {
            reduceMotion ? .opacity : .move(edge: edge).combined(with: .opacity)
        }

        /// A panel coming up from the bottom edge.
        static func rise(reduceMotion: Bool) -> AnyTransition {
            slide(from: .bottom, reduceMotion: reduceMotion)
        }
    }

    /// The shadow a focused control casts, black, from `y` below it (nothing at rest). The
    /// size goes with the control's: one value for each kind of control.
    enum Shadow {
        struct Lift {
            let opacity: Double
            let radius: CGFloat
            let y: CGFloat
        }

        static let pill = Lift(opacity: 0.55, radius: 22, y: 12)
        /// Round buttons.
        static let circle = Lift(opacity: 0.5, radius: 18, y: 10)
        /// Segmented options and the category button.
        static let chip = Lift(opacity: 0.5, radius: 16, y: 8)
        /// Settings and list rows.
        static let row = Lift(opacity: 0.45, radius: 18, y: 10)
        /// The TV channel list's row.
        static let channelRow = Lift(opacity: 0.5, radius: 24, y: 12)
        static let block = Lift(opacity: 0.55, radius: 18, y: 10)
        /// A profile's avatar.
        static let tile = Lift(opacity: 0.6, radius: 26, y: 16)
        /// A focused card's artwork, and the faint one under it at rest.
        static let card = Lift(opacity: 0.6, radius: 28, y: 18)
        static let cardRest = Lift(opacity: 0.25, radius: 8, y: 4)
        /// A soft shadow under a title or a label laid over artwork (always on).
        static let title = Lift(opacity: 0.35, radius: 12, y: 0)
        /// Under a small mark or a line laid over artwork: the watched mark, and a progress bar or a title
        /// on a card.
        static let mark = Lift(opacity: 0.35, radius: 6, y: 2)
        static let onArtwork = Lift(opacity: 0.4, radius: 6, y: 0)
        /// The large pictures that stand on a page: a playlist's or an album's cover, the music player's (on
        /// the lyrics page and on its own), a request's poster, the QR code's plate and the Up Next panel.
        static let collectionCover = Lift(opacity: 0.5, radius: 30, y: 18)
        static let lyricsCover = Lift(opacity: 0.35, radius: 30, y: 18)
        static let playerCover = Lift(opacity: 0.55, radius: 40, y: 24)
        static let requestPoster = Lift(opacity: 0.4, radius: 30, y: 10)
        static let codePlate = Lift(opacity: 0.45, radius: 30, y: 16)
        static let panel = Lift(opacity: 0.6, radius: 24, y: 12)
        /// The letters of a channel without a logo, and a line of captions.
        static let logoLetters = Lift(opacity: 0.25, radius: 2, y: 1)
        static let captionText = Lift(opacity: 0.9, radius: 4, y: 1)
    }

    /// A title's logo in place of its name (the TV app's title treatment). The logo fits (aspect fit, bottom left,
    /// on a transparent background) a box that is held for it while it loads, so the page does not move when it
    /// arrives. The sizes are the iOS app's 360 x 96 pt on the hero and 110 pt on a page (its 1194-pt iPad, which
    /// follows the TV app) scaled to this 1920-pt canvas, a little over 1.6 times.
    enum TitleLogo {
        struct Box {
            /// The widest and the tallest the logo gets.
            let width: CGFloat
            let height: CGFloat
            /// The width the title is set across when it is words (while the logo loads, or when it does not).
            let textWidth: CGFloat
        }

        /// On the Home hero.
        static let hero = Box(width: 580, height: 160, textWidth: Layout.heroColumnWidth)
        /// On the header of a film's, show's or episode's page.
        static let page = Box(width: 580, height: 180, textWidth: Layout.detailTitleWidth)
    }

    /// A saturated mid-dark colour derived from `key`, used for placeholders and hero tints.
    static func tint(for key: String) -> Color {
        // FNV-1a: `hashValue` is randomised per launch, this is not.
        var hash: UInt32 = 2_166_136_261
        for byte in key.utf8 {
            hash = (hash ^ UInt32(byte)) &* 16_777_619
        }
        let hue = Double(hash % 360) / 360
        return Color(hue: hue, saturation: 0.55, brightness: 0.42)
    }
}

extension View {
    /// `lift` under the view while it has focus; at rest no shadow.
    func focusShadow(_ lift: Theme.Shadow.Lift, isFocused: Bool) -> some View {
        shadow(color: .black.opacity(isFocused ? lift.opacity : 0), radius: lift.radius, y: lift.y)
    }

    /// `lift` under the view while it does not have focus (it fades out as `focusShadow`'s fades in).
    func restingShadow(_ lift: Theme.Shadow.Lift, isFocused: Bool) -> some View {
        shadow(color: .black.opacity(isFocused ? 0 : lift.opacity), radius: lift.radius, y: lift.y)
    }

    /// An always-on shadow of the design's.
    func softShadow(_ lift: Theme.Shadow.Lift) -> some View {
        shadow(color: .black.opacity(lift.opacity), radius: lift.radius, y: lift.y)
    }
}

extension Color {
    /// A colour from a 24-bit RGB value such as 0x0A84FF.
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}
