import CoreGraphics
import CoreText
import Foundation

/// CoreText drawing helpers for thumbnail generation.
///
/// AppKit-free on purpose: thumbnail extensions render off the main thread,
/// where `NSFont` and AppKit layout are off limits.
public enum ThumbnailCanvas {

    public struct MonospaceLayout: Sendable {
        /// Already trimmed to `columns`.
        public let lines: [String]
        public let columns: Int
        /// Width of one character cell on the canvas.
        public let advance: CGFloat
        /// Baseline-to-baseline height on the canvas.
        public let lineHeight: CGFloat
        /// The grid drawn at the theme's native size, ready to be scaled into the tile.
        public let raster: CGImage?
    }

    /// Both dimensions come from the file and the raster is one cell per
    /// character, so without a cap one long line asks for gigabytes of bitmap.
    public static let maximumColumns = 200
    public static let maximumRows = 300

    public static let margin: CGFloat = 4
    public static let largestFontSize: CGFloat = 14

    /// The context size that exactly fits `rows` × `columns` of monospaced text.
    ///
    /// Quick Look gives a maximum size, not a target; deriving the height from
    /// the real grid avoids dead bands under short art and letterboxing tall art.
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

        // Tall art is shown whole: shrink to the height and let the tile narrow.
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

        // Never collapse to a sliver.
        let floor = maximumSize.height * 0.30
        let height = min(max(needed, floor), maximumSize.height)
        return CGSize(width: max(canvasWidth, 16).rounded(), height: height.rounded())
    }

    /// Fits a block of monospaced text into `size`, scaling to the width.
    /// `scale` is pixels per point, so the raster is downscaled here, not while drawing.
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

        var fontSize = usableWidth / (metrics.advanceRatio * CGFloat(columns))
        fontSize = min(fontSize, maximumFontSize)
        let rowCount = CGFloat(min(max(lines.count, 1), maximumRows))
        if showsWholeHeight {
            fontSize = min(fontSize, usableHeight / (metrics.lineHeightRatio * rowCount))
        }
        fontSize = max(fontSize, 0.1)

        let advance = metrics.advanceRatio * fontSize
        // Exact pitch, same as the glyph cell — rows must tile like the preview's.
        let lineHeight = metrics.lineHeightRatio * fontSize

        let fittingLines = min(max(Int(usableHeight / max(lineHeight, 0.01)), 1), maximumRows)
        let visible = lines.prefix(fittingLines).map { String($0.prefix(columns)) }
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

    /// Downscales in linear light; `nil` when that would not shrink it.
    /// Averaging shade-glyph dithers (░▒▓) in gamma-encoded sRGB darkens them.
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

    /// Draws the pre-rendered raster. Glyphs drawn at fractional sizes leave
    /// antialiasing seams between block characters; a downscaled bitmap does not.
    public static func drawMonospace(
        _ layout: MonospaceLayout,
        in context: CGContext,
        size: CGSize,
        inset: CGFloat = margin
    ) {
        let blockWidth = layout.advance * CGFloat(layout.columns)
        let blockHeight = layout.lineHeight * CGFloat(layout.lines.count)
        let target = CGRect(x: max(inset, (size.width - blockWidth) / 2),
                            y: size.height - inset - blockHeight,
                            width: blockWidth, height: blockHeight)

        guard let image = layout.raster else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.interpolationQuality = .high
        context.draw(image, in: target)
    }

    /// Glyphs are positioned on an exact grid rather than shaped as a run, so
    /// box-drawing and block glyphs tile seamlessly.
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
            let baselineY = size.height - CGFloat(index) * lineHeight - ascent
            draw(line: line, font: font, at: CGPoint(x: 0, y: baselineY),
                 advance: advance, in: context)
        }
        return context.makeImage()
    }

    public static func fillBackground(_ context: CGContext, size: CGSize, theme: Theme) {
        context.setFillColor(theme.background.cgColor)
        context.fill(CGRect(origin: .zero, size: size))
    }

    /// Makes `logicalSize` cover the context's full pixel extent.
    ///
    /// On macOS 26 `QLThumbnailReply(contextSize:)` scales the bitmap but leaves
    /// the CTM at identity, so drawing in points fills only the bottom-left
    /// quarter at @2x. The correction is derived from the context, so it is a
    /// no-op if Apple ships the documented behaviour.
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
            // Skip anything the font cannot represent.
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

    /// Measures "M": some fonts report the font-wide metric loosely.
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
