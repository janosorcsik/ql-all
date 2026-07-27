import AppKit
import CoreGraphics
import CoreText
import Foundation

/// Colours and fonts, expressed so that both halves of the pipeline can use them.
///
/// Previews draw with AppKit (`NSColor`, `NSFont`); thumbnails draw with CoreText
/// and CoreGraphics on a background thread and must not touch AppKit's text stack.
/// So every value is stored device-independently and exposed twice.
///
/// v1 has no settings UI: sharing preferences between the host app and its
/// sandboxed extensions requires an App Group, which requires a paid developer
/// account (see docs/01-PLATFORM-CONSTRAINTS.md). Defaults are compiled in.
public struct Theme: Sendable {

    // MARK: Colour

    /// sRGB colour, safe to hand to CoreGraphics from any thread.
    public struct Color: Sendable, Equatable {
        public let red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat

        public init(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) {
            self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
        }

        /// Convenience for 8-bit hex literals: `Color(0x1E1E1E)`.
        public init(_ hex: UInt32, alpha: CGFloat = 1) {
            self.init(CGFloat((hex >> 16) & 0xFF) / 255,
                      CGFloat((hex >> 8) & 0xFF) / 255,
                      CGFloat(hex & 0xFF) / 255,
                      alpha)
        }

        public var cgColor: CGColor {
            CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
        }

        public var nsColor: NSColor {
            NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
        }
    }

    // MARK: Fields

    public let background: Color
    public let foreground: Color
    public let secondary: Color
    public let accent: Color
    /// PostScript name of the monospaced face, e.g. `Menlo-Regular`.
    public let monospaceName: String
    public let monospaceSize: CGFloat
    /// Multiplier on the font's natural line height. `1.0` is required for
    /// block-drawing art so that rows touch with no seam.
    public let lineHeightMultiple: CGFloat

    public init(
        background: Color,
        foreground: Color,
        secondary: Color,
        accent: Color,
        monospaceName: String = "Menlo-Regular",
        monospaceSize: CGFloat = 12,
        lineHeightMultiple: CGFloat = 1.0
    ) {
        self.background = background
        self.foreground = foreground
        self.secondary = secondary
        self.accent = accent
        self.monospaceName = monospaceName
        self.monospaceSize = monospaceSize
        self.lineHeightMultiple = lineHeightMultiple
    }

    // MARK: Fonts

    /// AppKit font for preview rendering. Main thread only.
    @MainActor
    public func nsFont(size: CGFloat? = nil) -> NSFont {
        let points = size ?? monospaceSize
        return NSFont(name: monospaceName, size: points)
            ?? NSFont.monospacedSystemFont(ofSize: points, weight: .regular)
    }

    /// CoreText font for thumbnail rendering. Thread safe.
    public func ctFont(size: CGFloat? = nil) -> CTFont {
        let points = size ?? monospaceSize
        return CTFontCreateWithName(monospaceName as CFString, points, nil)
    }

    // MARK: Presets

    /// The scene look: black canvas, warm off-white text. Used by the NFO group,
    /// which is what these files were authored against.
    public static let asciiArt = Theme(
        background: Color(0x000000),
        foreground: Color(0xD8D8D8),
        secondary: Color(0x808080),
        accent: Color(0x4FC1FF),
        monospaceName: "Menlo-Regular",
        monospaceSize: 12,
        lineHeightMultiple: 1.0
    )

    /// General dark editor look, for the text-heavy groups.
    public static let editor = Theme(
        background: Color(0x1E1E1E),
        foreground: Color(0xD4D4D4),
        secondary: Color(0x858585),
        accent: Color(0x4FC1FF),
        monospaceName: "Menlo-Regular",
        monospaceSize: 12,
        lineHeightMultiple: 1.2
    )

    /// Long-form look: the editor palette with prose leading. Used by the
    /// Markdown and EPUB groups.
    ///
    /// It used to be a warm paper-dark brown, on the theory that a softer
    /// palette reads better over pages of prose. In practice it just made the
    /// suite look like two different apps depending on which file you hit
    /// spacebar on, so the colours are now `editor`'s and only the line height
    /// differs — that is the part that actually helps long-form reading.
    public static let reading = Theme(
        background: Color(0x1E1E1E),
        foreground: Color(0xD4D4D4),
        secondary: Color(0x858585),
        accent: Color(0x4FC1FF),
        monospaceName: "Menlo-Regular",
        monospaceSize: 12,
        lineHeightMultiple: 1.35
    )
}
