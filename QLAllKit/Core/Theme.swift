import AppKit
import CoreGraphics
import CoreText
import Foundation

/// Stored device-independently so previews (AppKit, dynamic colours) and
/// thumbnails (CoreGraphics, any thread) share the same values.
public struct Theme: Sendable {

    /// Safe to hand to CoreGraphics from any thread.
    public struct RGBA: Sendable, Equatable {
        public let red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat

        public init(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) {
            self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
        }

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

        func withAlpha(_ alpha: CGFloat) -> RGBA { RGBA(red, green, blue, self.alpha * alpha) }
    }

    public enum Semantic: Sendable, Equatable {
        case textBackground, label, secondaryLabel, accent

        var nsColor: NSColor {
            switch self {
            case .textBackground: return .textBackgroundColor
            case .label: return .labelColor
            case .secondaryLabel: return .secondaryLabelColor
            case .accent: return .controlAccentColor
            }
        }

        /// Dark-mode value, for the CoreGraphics path.
        var fallback: RGBA {
            switch self {
            case .textBackground: return RGBA(0x1E1E1E)
            case .label: return RGBA(1, 1, 1, 0.85)
            case .secondaryLabel: return RGBA(1, 1, 1, 0.55)
            case .accent: return RGBA(0x0A84FF)
            }
        }
    }

    public struct Color: Sendable, Equatable {
        enum Storage: Sendable, Equatable {
            case fixed(RGBA)
            case adaptive(light: RGBA, dark: RGBA)
            case system(Semantic)
        }

        let storage: Storage
        let alpha: CGFloat

        init(_ storage: Storage, alpha: CGFloat = 1) {
            self.storage = storage
            self.alpha = alpha
        }

        public init(_ hex: UInt32, alpha: CGFloat = 1) {
            self.init(.fixed(RGBA(hex, alpha: alpha)))
        }

        public init(light: UInt32, dark: UInt32) {
            self.init(.adaptive(light: RGBA(light), dark: RGBA(dark)))
        }

        public static func system(_ semantic: Semantic) -> Color { Color(.system(semantic)) }

        /// Stays dynamic; `withAlphaComponent` on the `NSColor` would freeze the appearance.
        public func withAlpha(_ alpha: CGFloat) -> Color {
            Color(storage, alpha: self.alpha * alpha)
        }

        /// The dark-appearance side, for CoreGraphics.
        public var rgba: RGBA {
            switch storage {
            case .fixed(let value): return value.withAlpha(alpha)
            case .adaptive(_, let dark): return dark.withAlpha(alpha)
            case .system(let semantic): return semantic.fallback.withAlpha(alpha)
            }
        }

        public var cgColor: CGColor { rgba.cgColor }

        /// Resolved at draw time. Creating it is thread-safe; drawing with it is not.
        public var nsColor: NSColor {
            switch storage {
            case .fixed(let value):
                return value.withAlpha(alpha).nsColor
            case .adaptive(let light, let dark):
                let alpha = self.alpha
                return NSColor(name: nil) { appearance in
                    (appearance.isDark ? dark : light).withAlpha(alpha).nsColor
                }
            case .system(let semantic):
                guard alpha < 1 else { return semantic.nsColor }
                let alpha = self.alpha
                return NSColor(name: nil) { appearance in
                    appearance.resolving(semantic.nsColor).withAlphaComponent(alpha)
                }
            }
        }
    }

    public let background: Color
    public let foreground: Color
    public let secondary: Color
    public let accent: Color
    /// PostScript name of a bundled monospaced face; `nil` is SF Mono.
    public let monospaceName: String?
    public let monospaceSize: CGFloat

    public init(
        background: Color,
        foreground: Color,
        secondary: Color,
        accent: Color,
        monospaceName: String? = nil,
        monospaceSize: CGFloat = Design.TypeSize.code
    ) {
        self.background = background
        self.foreground = foreground
        self.secondary = secondary
        self.accent = accent
        self.monospaceName = monospaceName
        self.monospaceSize = monospaceSize
    }

    @MainActor
    public func nsFont(size: CGFloat? = nil) -> NSFont {
        Self.registerBundledFonts()
        let points = size ?? monospaceSize
        return monospaceName.flatMap { NSFont(name: $0, size: points) }
            ?? Design.mono(points)
    }

    /// Thread safe, for thumbnails.
    public func ctFont(size: CGFloat? = nil) -> CTFont {
        Self.registerBundledFonts()
        let points = size ?? monospaceSize
        guard let monospaceName else { return Design.mono(points) as CTFont }
        return CTFontCreateWithName(monospaceName as CFString, points, nil)
    }

    private final class BundleToken {}

    /// Process-scoped: each extension is its own process and registers its own copy.
    private static let bundledFonts: Void = {
        let bundle = Bundle(for: BundleToken.self)
        for url in bundle.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? [] {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }()

    private static func registerBundledFonts() { _ = bundledFonts }

    /// Fixed in both appearances: the artwork's own palette. The VGA font is a
    /// bitmap design at 16 pt whose block characters fill the cell.
    public static let asciiArt = Theme(
        background: Color(0x000000),
        foreground: Color(0xD8D8D8),
        secondary: Color(0x808080),
        accent: Color(0x4FC1FF),
        monospaceName: "MorePerfectDOSVGA",
        monospaceSize: 16
    )

    public static let editor = Theme(
        background: .system(.textBackground),
        foreground: .system(.label),
        secondary: .system(.secondaryLabel),
        accent: .system(.accent)
    )
}

public extension NSAppearance {
    var isDark: Bool {
        bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    func resolving(_ color: NSColor) -> NSColor {
        var resolved = color
        performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB) ?? color
        }
        return resolved
    }
}

/// Sets the layer colour in `updateLayer()`, not `init`, so it follows appearance changes.
@MainActor
open class ThemedBackgroundView: NSView {
    public let background: Theme.Color

    public init(background: Theme.Color) {
        self.background = background
        super.init(frame: .zero)
        wantsLayer = true
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    open override var wantsUpdateLayer: Bool { true }

    open override func updateLayer() {
        layer?.backgroundColor = background.nsColor.cgColor
    }
}
