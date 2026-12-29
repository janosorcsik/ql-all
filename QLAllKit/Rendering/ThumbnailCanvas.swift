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
        /// The widest line in characters — the grid width the art was authored
        /// for, up to `maximumColumns`.
        public let columns: Int
        /// Width of one character cell on the canvas.
        public let advance: CGFloat
        /// Height of one character cell (baseline to baseline) on the canvas.
        public let lineHeight: CGFloat
        /// The grid drawn at the theme's native size, ready to be scaled into
        /// the tile. `nil` when the bitmap could not be made.
        public let raster: CGImage?
    }

    /// Widest and tallest grid a thumbnail keeps. Art is authored for 80
    /// columns and the widest ANSI canvases for 160; past that a cell is under
    /// two pixels on any tile. Both numbers come from the file, and the raster
    /// is one glyph cell per character, so without the cap a single long line
    /// in a few kilobytes of text asks for gigabytes of bitmap.
    public static let maximumColumns = 200
    public static let maximumRows = 300

    /// Default padding around the art, and the size short art stops growing at.
    public static let margin: CGFloat = 4
    public static let largestFontSize: CGFloat = 14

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
        inset: CGFloat = margin,
        maximumFontSize: CGFloat = largestFontSize,
        showsWholeHeight: Bool = true
    ) -> CGSize {
        let columns = min(max(columns, 1), maximumColumns)
        let rows = min(max(rows, 1), maximumRows)
        let width = max(maximumSize.width, 16)

        let metrics = Metrics(theme: theme)
        var fontSize = max(width - inset * 2, 1) / (metrics.advanceRatio * CGFloat(columns))
        fontSize = min(max(fontSize, 1), maximumFontSize)

        // Not rounded: the font size is fractional, so a whole-point pitch would
        // leave a gap under every row and break up block/box-drawing art.
        var lineHeight = metrics.lineHeightRatio * fontSize
        var needed = CGFloat(rows) * lineHeight + inset * 2

        // Poster-sized art (a whole 80 x 250 NFO is common) is shown whole, not
        // as its top: shrink to the height and let the tile get narrower.
        var canvasWidth = width
        if showsWholeHeight, needed > maximumSize.height {
            let fitted = max((maximumSize.height - inset * 2) / (metrics.lineHeightRatio * CGFloat(rows)), 0.1)
            if fitted < fontSize {
                fontSize = fitted
                lineHeight = metrics.lineHeightRatio * fontSize
                needed = CGFloat(rows) * lineHeight + inset * 2
                canvasWidth = min(width, metrics.advanceRatio * fontSize * CGFloat(columns) + inset * 2)
            }
        }

        // Never collapse to a sliver: a handful of lines still deserves a thumbnail
        // with enough presence to read as an icon.
        let floor = maximumSize.height * 0.30
        let height = min(max(needed, floor), maximumSize.height)
        return CGSize(width: max(canvasWidth, 16).rounded(), height: height.rounded())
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
    ///   - scale: Pixels per point of the tile, so the art can be brought to its
    ///     final pixel size here rather than while drawing.
    public static func layoutMonospace(
        lines: [String],
        in size: CGSize,
        theme: Theme,
        inset: CGFloat = margin,
        maximumFontSize: CGFloat = largestFontSize,
        scale: CGFloat = 1,
        showsWholeHeight: Bool = true
    ) -> MonospaceLayout {
        let usableWidth = max(size.width - inset * 2, 1)
        let usableHeight = max(size.height - inset * 2, 1)

        let columns = min(max(lines.reduce(0) { max($0, $1.count) }, 1), maximumColumns)

        let metrics = Metrics(theme: theme)

        // Point size at which `columns` characters exactly fill the usable width.
        var fontSize = usableWidth / (metrics.advanceRatio * CGFloat(columns))
        fontSize = min(fontSize, maximumFontSize)
        // Tall art is shrunk to show it whole rather than cropped to its top.
        let rowCount = CGFloat(min(max(lines.count, 1), maximumRows))
        if showsWholeHeight {
            fontSize = min(fontSize, usableHeight / (metrics.lineHeightRatio * rowCount))
        }
        fontSize = max(fontSize, 0.1)

        let advance = metrics.advanceRatio * fontSize
        // Exact pitch, same as the glyph cell — rows must tile like the preview's.
        let lineHeight = metrics.lineHeightRatio * fontSize

        let fittingLines = min(max(Int(usableHeight / max(lineHeight, 0.01)), 1), maximumRows)
        // Wider lines are cropped, the same way taller art is.
        let visible = lines.prefix(fittingLines).map { String($0.prefix(columns)) }
        // Rasterised here, with the layout, so that drawing only paints.
        let native = renderNative(lines: visible, columns: columns, theme: theme)
        let pixelWidth = Int((advance * CGFloat(columns) * scale).rounded())
        let pixelHeight = Int((lineHeight * CGFloat(visible.count) * scale).rounded())
        return MonospaceLayout(
            lines: visible,
            columns: columns,
            advance: advance,
            lineHeight: lineHeight,
            raster: native.map { downscaled($0, width: pixelWidth, height: pixelHeight) ?? $0 }
        )
    }

    /// `image` reduced to `width` × `height` pixels, averaged in linear light.
    /// `nil` when that would not shrink it.
    ///
    /// Shade glyphs (░▒▓) are dither patterns of full-brightness pixels. Scaled
    /// in an 8-bit sRGB context the pattern is averaged on gamma-encoded values:
    /// a half-lit dither of 0xD8 comes out as 108 where the eye sees 158, so the
    /// icon was visibly darker than the preview it opens into.
    private static func downscaled(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, width < image.width,
              let linear = CGColorSpace(name: CGColorSpace.linearSRGB),
              let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 16, bytesPerRow: 0,
                                      space: linear,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// Draws a monospaced layout into `context`.
    ///
    /// The art was rendered once at the theme's native size (where a cell is a
    /// whole number of pixels, e.g. 8×16 for the VGA face) and scaled down to
    /// the target rectangle's pixel size by the layout. Drawing glyphs directly at a fractional
    /// thumbnail size put cell edges between pixels, and antialiasing left a
    /// faint grid of seams between block glyphs; downscaling a seamless bitmap
    /// averages pixels instead, so block and box-drawing art stays solid.
    public static func drawMonospace(
        _ layout: MonospaceLayout,
        in context: CGContext,
        size: CGSize,
        inset: CGFloat = margin
    ) {
        let blockWidth = layout.advance * CGFloat(layout.columns)
        let blockHeight = layout.lineHeight * CGFloat(layout.lines.count)
        // Centre the block horizontally when the art is narrower than the canvas.
        let target = CGRect(x: max(inset, (size.width - blockWidth) / 2),
                            y: size.height - inset - blockHeight,
                            width: blockWidth, height: blockHeight)

        guard let image = layout.raster else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.interpolationQuality = .high
        context.draw(image, in: target)
    }

    /// The lines drawn at `theme.monospaceSize`, one pixel per point, glyph by
    /// glyph on an exact grid. Positioning each character explicitly rather than
    /// letting CoreText shape a run guarantees a perfect cell grid, so box-drawing
    /// and block glyphs tile seamlessly.
    private static func renderNative(lines: [String], columns: Int, theme: Theme) -> CGImage? {
        let metrics = Metrics(theme: theme)
        let fontSize = theme.monospaceSize
        let font = theme.ctFont(size: fontSize)
        let advance = metrics.advanceRatio * fontSize
        let lineHeight = metrics.lineHeightRatio * fontSize
        let ascent = CTFontGetAscent(font)

        let width = Int((advance * CGFloat(columns)).rounded(.up))
        let height = Int((lineHeight * CGFloat(lines.count)).rounded(.up))
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      // Tagged, so the conversion to linear light is defined.
                                      space: CGColorSpace(name: CGColorSpace.sRGB)
                                          ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        let size = CGSize(width: width, height: height)
        fillBackground(context, size: size, theme: theme)
        context.setShouldSmoothFonts(false)
        context.setShouldSubpixelPositionFonts(false)
        context.setShouldSubpixelQuantizeFonts(false)
        context.setShouldAntialias(true)
        context.setFillColor(theme.foreground.cgColor)
        context.textMatrix = .identity

        for (index, line) in lines.enumerated() where !line.isEmpty {
            // CoreGraphics origin is bottom-left; line 0 goes at the top.
            let baselineY = size.height - CGFloat(index) * lineHeight - ascent
            draw(line: line, font: font, at: CGPoint(x: 0, y: baselineY),
                 advance: advance, in: context)
        }
        return context.makeImage()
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
