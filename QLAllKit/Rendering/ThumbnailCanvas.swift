import CoreGraphics
import CoreText
import Foundation

/// CoreText drawing helpers for thumbnail generation.
///
/// Everything here is deliberately AppKit-free and `Sendable`. Thumbnail
/// extensions run in a short-lived, sandboxed XPC process with a tight time
/// budget, off the main thread — `NSFont`, `NSAttributedString` and any AppKit
/// layout path are off limits. CoreText is thread-safe and fast enough to render
/// a full screen of monospaced text in well under a millisecond.
public enum ThumbnailCanvas {

    /// A block of monospaced lines measured for a fixed-width grid.
    public struct MonospaceLayout: Sendable {
        /// The lines to draw, already trimmed to `columns`.
        public let lines: [String]
        /// The widest line in characters — the grid width the art was authored for.
        public let columns: Int
        /// Point size that makes `columns` characters fit the target width.
        public let fontSize: CGFloat
        /// Horizontal advance of one character at `fontSize`.
        public let advance: CGFloat
        /// Distance between baselines at `fontSize`.
        public let lineHeight: CGFloat
        /// Ascent above the baseline at `fontSize`.
        public let ascent: CGFloat
    }

    /// The context size that exactly fits `rows` × `columns` of monospaced text.
    ///
    /// Quick Look hands us a *maximum* size, not a target. Deriving the height from
    /// the real grid — rather than guessing an aspect ratio up front — is what stops
    /// short art from leaving a dead band at the bottom of the thumbnail, and stops
    /// tall art from being letterboxed.
    ///
    /// The width is always taken in full: ASCII art is authored for a fixed column
    /// count, so filling the width is what keeps it legible. The height then follows
    /// and is capped at the maximum, which crops the art rather than shrinking it
    /// further — below roughly 5 pt, box-drawing glyphs stop resolving at all.
    public static func fittingSize(
        columns: Int,
        rows: Int,
        in maximumSize: CGSize,
        theme: Theme,
        inset: CGFloat = 4,
        maximumFontSize: CGFloat = 14
    ) -> CGSize {
        let columns = max(columns, 1)
        let rows = max(rows, 1)
        let width = max(maximumSize.width, 16)

        let metrics = Metrics(theme: theme)
        var fontSize = max(width - inset * 2, 1) / (metrics.advanceRatio * CGFloat(columns))
        fontSize = min(max(fontSize, 1), maximumFontSize)

        let lineHeight = (metrics.lineHeightRatio * fontSize).rounded(.up)
        let needed = CGFloat(rows) * lineHeight + inset * 2

        // Never collapse to a sliver: a handful of lines still deserves a thumbnail
        // with enough presence to read as an icon.
        let floor = maximumSize.height * 0.30
        let height = min(max(needed, floor), maximumSize.height)
        return CGSize(width: width.rounded(), height: height.rounded())
    }

    /// Fits a block of monospaced text into `size`.
    ///
    /// ASCII art is authored for a fixed column count (classically 80). Scaling to
    /// the *width* is what keeps the art recognisable; the height then follows, and
    /// we simply take as many lines as fit. Cropping is preferable to shrinking
    /// further, because at small point sizes box-drawing glyphs turn to mush.
    ///
    /// - Parameters:
    ///   - lines: Source lines, longest-first is not required.
    ///   - size: The context size in points (already device-scaled by the caller).
    ///   - theme: Supplies the font family.
    ///   - inset: Padding on each side, in points.
    ///   - maximumFontSize: Upper clamp so short art does not become comically large.
    public static func layoutMonospace(
        lines: [String],
        in size: CGSize,
        theme: Theme,
        inset: CGFloat = 4,
        maximumFontSize: CGFloat = 14
    ) -> MonospaceLayout {
        let usableWidth = max(size.width - inset * 2, 1)
        let usableHeight = max(size.height - inset * 2, 1)

        let columns = max(lines.reduce(0) { max($0, $1.count) }, 1)

        let metrics = Metrics(theme: theme)

        // Point size at which `columns` characters exactly fill the usable width.
        var fontSize = usableWidth / (metrics.advanceRatio * CGFloat(columns))
        fontSize = min(fontSize, maximumFontSize)
        fontSize = max(fontSize, 1)

        let advance = metrics.advanceRatio * fontSize
        let lineHeight = (metrics.lineHeightRatio * fontSize).rounded(.up)
        let scaled = theme.ctFont(size: fontSize)
        let ascent = CTFontGetAscent(scaled)

        let fittingLines = max(Int(usableHeight / max(lineHeight, 1)), 1)
        return MonospaceLayout(
            lines: Array(lines.prefix(fittingLines)),
            columns: columns,
            fontSize: fontSize,
            advance: advance,
            lineHeight: lineHeight,
            ascent: ascent
        )
    }

    /// Draws a monospaced layout into `context`, glyph by glyph on an exact grid.
    ///
    /// Positioning each character explicitly rather than letting CoreText shape a
    /// run is the whole point: it guarantees a perfect character cell grid, so
    /// box-drawing and block glyphs tile seamlessly. A shaped run would apply
    /// kerning and fractional advances and the art would drift out of alignment.
    public static func drawMonospace(
        _ layout: MonospaceLayout,
        in context: CGContext,
        size: CGSize,
        theme: Theme,
        inset: CGFloat = 4
    ) {
        let font = theme.ctFont(size: layout.fontSize)
        context.saveGState()
        defer { context.restoreGState() }

        context.setShouldSmoothFonts(false)
        context.setShouldSubpixelPositionFonts(false)
        context.setShouldSubpixelQuantizeFonts(false)
        context.setShouldAntialias(true)
        context.setFillColor(theme.foreground.cgColor)
        // CoreGraphics text origin is bottom-left; flip so line 0 is at the top.
        context.textMatrix = .identity

        // Stem darkening. A 78-column NFO scaled into a 512 pt thumbnail lands
        // around 6 pt, where a glyph stem is thinner than a pixel: antialiasing
        // then spreads it over two pixels at partial coverage and the whole image
        // reads as dark grey rather than the intended light-on-black. Stroking the
        // outline in the fill colour restores the weight. Above ~11 pt the stems
        // already cover a pixel, so we leave the shapes untouched.
        if layout.fontSize < 11 {
            context.setStrokeColor(theme.foreground.cgColor)
            context.setLineWidth(layout.fontSize * 0.11)
            context.setLineJoin(.round)
            context.setTextDrawingMode(.fillStroke)
        }

        // Centre the block horizontally when the art is narrower than the canvas.
        let blockWidth = layout.advance * CGFloat(layout.columns)
        let originX = max(inset, (size.width - blockWidth) / 2)

        for (index, line) in layout.lines.enumerated() {
            guard !line.isEmpty else { continue }
            let baselineY = size.height - inset - CGFloat(index) * layout.lineHeight - layout.ascent
            guard baselineY > -layout.lineHeight else { break }
            draw(line: line, font: font, at: CGPoint(x: originX, y: baselineY),
                 advance: layout.advance, in: context)
        }
    }

    /// Fills the whole context with the theme background.
    public static func fillBackground(_ context: CGContext, size: CGSize, theme: Theme) {
        context.setFillColor(theme.background.cgColor)
        context.fill(CGRect(origin: .zero, size: size))
    }

    /// Makes `logicalSize` cover the context's full pixel extent.
    ///
    /// `QLThumbnailReply(contextSize:)` is documented as taking points, with the
    /// backing bitmap being `contextSize * request.scale` pixels and the CTM scaled
    /// to match. In practice on macOS 26 the bitmap *is* scaled but the CTM is left
    /// at identity, so drawing in points fills only the bottom-left `1/scale` of
    /// each axis — at `@2x` exactly a quarter of the tile, anchored bottom-left
    /// because CoreGraphics' origin is bottom-left.
    ///
    /// Rather than hard-coding either behaviour, derive the correction from the
    /// context itself: compare the device pixels per logical unit we need against
    /// the scale the CTM already applies. That is a no-op if Apple ever ships the
    /// documented behaviour, and it also gives us the full resolution of the tile.
    ///
    /// - Returns: The factor that was applied (1 when nothing was needed).
    @discardableResult
    public static func normalize(_ context: CGContext, logicalSize: CGSize) -> CGFloat {
        guard logicalSize.width > 0 else { return 1 }
        let pixels = CGFloat(context.width)
        guard pixels > 0 else { return 1 }

        let ctm = context.ctm
        // Uniform scale magnitude of the current transform, flip-agnostic.
        let current = (abs(ctm.a * ctm.d - ctm.b * ctm.c)).squareRoot()
        guard current > 0 else { return 1 }

        let factor = (pixels / logicalSize.width) / current
        guard factor.isFinite, factor > 0, abs(factor - 1) > 0.01 else { return 1 }
        context.scaleBy(x: factor, y: factor)
        return factor
    }

    // MARK: - Private

    /// Font metrics normalised to a 1 pt em, so they can be scaled linearly.
    ///
    /// A monospaced face's advance is exactly proportional to point size, so one
    /// measurement at a large reference size is both cheaper and more accurate than
    /// re-measuring per candidate size.
    private struct Metrics {
        let advanceRatio: CGFloat
        let lineHeightRatio: CGFloat

        init(theme: Theme) {
            let reference: CGFloat = 100
            let probe = theme.ctFont(size: reference)
            advanceRatio = monospaceAdvance(of: probe) / reference
            lineHeightRatio =
                (CTFontGetAscent(probe) + CTFontGetDescent(probe) + CTFontGetLeading(probe)) / reference
        }
    }

    /// Draws one line placing every character on a fixed pitch.
    private static func draw(
        line: String,
        font: CTFont,
        at origin: CGPoint,
        advance: CGFloat,
        in context: CGContext
    ) {
        var glyphs: [CGGlyph] = []
        var positions: [CGPoint] = []
        glyphs.reserveCapacity(line.count)
        positions.reserveCapacity(line.count)

        var column = 0
        for character in line {
            defer { column += 1 }
            if character == " " { continue }
            // A character may need more than one UTF-16 unit; box-drawing does not,
            // but be safe and skip anything the font cannot represent.
            let utf16 = Array(String(character).utf16)
            var buffer = [CGGlyph](repeating: 0, count: utf16.count)
            let ok = CTFontGetGlyphsForCharacters(font, utf16, &buffer, utf16.count)
            guard ok, let glyph = buffer.first, glyph != 0 else { continue }
            glyphs.append(glyph)
            positions.append(CGPoint(x: origin.x + CGFloat(column) * advance, y: origin.y))
        }

        guard !glyphs.isEmpty else { return }
        CTFontDrawGlyphs(font, glyphs, positions, glyphs.count, context)
    }

    /// The advance width of a representative character.
    ///
    /// `CTFontGetAdvancesForGlyphs` on "M" is reliable for monospaced faces and
    /// avoids depending on a font-wide metric that some fonts report loosely.
    private static func monospaceAdvance(of font: CTFont) -> CGFloat {
        var glyph = CGGlyph(0)
        var character: UniChar = 0x4D  // "M"
        guard CTFontGetGlyphsForCharacters(font, &character, &glyph, 1) else {
            return CTFontGetSize(font) * 0.6
        }
        var advance = CGSize.zero
        CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &advance, 1)
        return advance.width > 0 ? advance.width : CTFontGetSize(font) * 0.6
    }
}
