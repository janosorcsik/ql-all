import AppKit
import Foundation

/// Custom backgrounds that TextKit has no attribute for: rounded block bands,
/// rounded inline code chips, and blockquote bars.
///
/// TextKit's `.backgroundColor` is a *character* attribute: it paints exactly
/// the glyphs it covers, square and full line height. Three attributes opt out:
/// - ``NSAttributedString/Key/qlBlockBackground``: a fenced code block, painted
///   as one rounded band across the whole text container.
/// - ``NSAttributedString/Key/qlInlineCodeChip``: inline code, painted as a
///   padded, rounded chip anchored to the baseline.
/// - ``NSAttributedString/Key/qlBlockquoteLevels``: a margin bar per quote level.
/// Anything else falls through to the stock behaviour untouched.
///
/// Requires TextKit 1. An `NSTextView` only uses an `NSLayoutManager` when it is
/// built around one explicitly (`NSTextView(frame:textContainer:)`); the plain
/// `NSTextView()` initialiser opts into TextKit 2, where this class is never
/// consulted.
public final class BlockBackgroundLayoutManager: NSLayoutManager {

    /// Vertical breathing room around a block band, taken from the gap the
    /// paragraph spacing carved out, in points.
    private let blockPaddingY: CGFloat = 12
    private let blockRadius: CGFloat = 6

    /// The indentation step of the Markdown builder, used to place quote bars.
    private let quoteStep: CGFloat = 26

    override public func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        if let storage = textStorage, let container = textContainers.first {
            let chars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
            drawBlockBands(storage: storage, container: container, chars: chars, origin: origin)
            drawQuoteBars(storage: storage, container: container, chars: chars, origin: origin)
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }

    /// One rounded band per block, from line-fragment geometry rather than glyph
    /// rectangles: a fragment that holds nothing but a newline has no glyph rect
    /// at all. Fragment rects include the paragraph spacing before and after the
    /// line, so those are cut off the first and last line and replaced by an
    /// even padding.
    private func drawBlockBands(storage: NSTextStorage, container: NSTextContainer,
                                chars: NSRange, origin: NSPoint) {
        let padding = container.lineFragmentPadding
        let left = origin.x + padding
        let width = container.size.width - 2 * padding
        guard width > 0 else { return }

        var drawn = Set<Int>()
        let all = NSRange(location: 0, length: storage.length)
        storage.enumerateAttribute(.qlBlockBackground, in: chars) { value, visible, _ in
            guard value != nil else { return }
            var full = NSRange()
            _ = storage.attribute(.qlBlockBackground, at: visible.location,
                                  longestEffectiveRange: &full, in: all)
            guard drawn.insert(full.location).inserted,
                  let color = storage.attribute(.backgroundColor, at: full.location,
                                                effectiveRange: nil) as? NSColor
            else { return }

            let glyphs = glyphRange(forCharacterRange: full, actualCharacterRange: nil)
            var top = CGFloat.greatestFiniteMagnitude
            var bottom = -CGFloat.greatestFiniteMagnitude
            enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in
                top = min(top, rect.minY)
                bottom = max(bottom, rect.maxY)
            }
            guard bottom > top else { return }

            let before = (storage.attribute(.paragraphStyle, at: full.location,
                                            effectiveRange: nil) as? NSParagraphStyle)?
                .paragraphSpacingBefore ?? 0
            // The spacing is only part of the last fragment when a newline
            // ends the paragraph; the document's final newline is trimmed.
            let endsWithNewline = (storage.string as NSString).character(at: NSMaxRange(full) - 1) == 10
            let after = !endsWithNewline ? 0 : (storage.attribute(.paragraphStyle, at: NSMaxRange(full) - 1,
                                           effectiveRange: nil) as? NSParagraphStyle)?
                .paragraphSpacing ?? 0
            let band = NSRect(x: left, y: origin.y + top + before - blockPaddingY,
                              width: width,
                              height: bottom - top - before - after + 2 * blockPaddingY)
            color.setFill()
            NSBezierPath(roundedRect: band, xRadius: blockRadius, yRadius: blockRadius).fill()
        }
    }

    /// A vertical bar in the margin for every quote level of a run. A bar runs
    /// through the paragraph gaps inside one quote, so it reads as one line.
    private func drawQuoteBars(storage: NSTextStorage, container: NSTextContainer,
                               chars: NSRange, origin: NSPoint) {
        var runs: [Int: [NSRange]] = [:]
        storage.enumerateAttribute(.qlBlockquoteLevels, in: chars) { value, range, _ in
            guard let levels = value as? [Int] else { return }
            for level in levels {
                if let last = runs[level]?.last, NSMaxRange(last) == range.location {
                    runs[level]![runs[level]!.count - 1] = NSUnionRange(last, range)
                } else {
                    runs[level, default: []].append(range)
                }
            }
        }
        guard !runs.isEmpty else { return }

        Prose.quoteBorder.setFill()
        let order = runs.keys.sorted()
        for (level, ranges) in runs {
            // Quote text sits 20 pt right of the bar, not a full list step.
            let nesting = CGFloat(order.firstIndex(of: level) ?? 0)
            let x = origin.x + container.lineFragmentPadding + CGFloat(level) * quoteStep - 6 * nesting
            for range in ranges {
                let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                var top = CGFloat.greatestFiniteMagnitude
                var bottom = -CGFloat.greatestFiniteMagnitude
                enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in
                    top = min(top, rect.minY)
                    bottom = max(bottom, rect.maxY)
                }
                guard bottom > top else { continue }

                var trailing: CGFloat = 0
                let end = NSMaxRange(range)
                let continues = end < storage.length
                    && (storage.attribute(.qlBlockquoteLevels, at: end, effectiveRange: nil)
                        as? [Int])?.contains(level) == true
                if !continues, (storage.string as NSString).character(at: end - 1) == 10 {
                    trailing = (storage.attribute(.paragraphStyle, at: end - 1,
                                                  effectiveRange: nil) as? NSParagraphStyle)?
                        .paragraphSpacing ?? 0
                }
                let leading = (storage.attribute(.paragraphStyle, at: range.location,
                                                 effectiveRange: nil) as? NSParagraphStyle)?
                    .paragraphSpacingBefore ?? 0
                let bar = NSRect(x: x, y: origin.y + top + leading, width: 4,
                                 height: max(0, bottom - top - leading - trailing))
                NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
            }
        }
    }

    override public func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>,
                                                 count rectCount: Int,
                                                 forCharacterRange charRange: NSRange,
                                                 color: NSColor) {
        // Block runs were painted above; painting them again glyph-tight would
        // double the alpha of a translucent tint exactly under the text.
        if let storage = textStorage,
           charRange.location < storage.length,
           storage.attribute(.qlBlockBackground, at: charRange.location, effectiveRange: nil) != nil {
            return
        }
        guard let storage = textStorage, charRange.location < storage.length,
              let font = storage.attribute(.font, at: charRange.location,
                                           effectiveRange: nil) as? NSFont,
              storage.attribute(.qlInlineCodeChip, at: charRange.location,
                                effectiveRange: nil) != nil
        else {
            super.fillBackgroundRectArray(rectArray, count: rectCount,
                                          forCharacterRange: charRange, color: color)
            return
        }

        // Inline code chip: rounded, a little wider than the glyphs and only as
        // tall as the font, instead of the full line fragment.
        color.setFill()
        // Proportions follow the web design: padding .16em .42em, radius 6px.
        let padY = font.pointSize * 0.16
        let padX = font.pointSize * 0.42
        let height = ceil(font.ascender - font.descender + font.leading) + padY * 2
        let glyph = glyphIndexForCharacter(at: charRange.location)
        // The line height multiple puts its extra leading above the text, so
        // centring in the fragment sits too high. Anchor to the baseline.
        let baseline = location(forGlyphAt: glyph).y
        for index in 0..<rectCount {
            var rect = rectArray[index].insetBy(dx: -padX, dy: 0)
            if height < rect.height {
                rect.origin.y += baseline - font.ascender - padY
                rect.size.height = height
            }
            let radius: CGFloat = 6
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        }
    }
}

extension NSAttributedString.Key {
    /// Marks a run whose `.backgroundColor` should be painted edge to edge.
    ///
    /// Carried as a separate key rather than a distinct colour so that block and
    /// inline code can keep sharing one tint.
    public static let qlBlockBackground = NSAttributedString.Key("QLAllBlockBackground")

    /// Marks an inline code run whose `.backgroundColor` is drawn as a rounded chip.
    public static let qlInlineCodeChip = NSAttributedString.Key("QLAllInlineCodeChip")

    /// `[Int]` of the quote nesting levels (indent of each enclosing quote)
    /// a run sits in; the layout manager draws one margin bar per level.
    public static let qlBlockquoteLevels = NSAttributedString.Key("QLAllBlockquoteLevels")
}


/// The tailwindcss-typography `prose` (gray) palette: the default colours for
/// light appearance and the `prose-invert` ones for dark.
public enum Prose {
    private static func gray(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    private static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    public static let body = dynamic(light: gray(0x374151), dark: gray(0xD1D5DB))
    public static let headings = dynamic(light: gray(0x111827), dark: gray(0xFFFFFF))
    public static let quotes = dynamic(light: gray(0x111827), dark: gray(0xF3F4F6))
    public static let counters = dynamic(light: gray(0x6B7280), dark: gray(0x9CA3AF))
    public static let bullets = dynamic(light: gray(0xD1D5DB), dark: gray(0x4B5563))
    public static let hr = dynamic(light: gray(0xE5E7EB), dark: gray(0x374151))
    public static let quoteBorder = dynamic(light: gray(0xE5E7EB), dark: gray(0x374151))
    public static let preCode = dynamic(light: gray(0x1F2937), dark: gray(0xD1D5DB))
    public static let preBackground = dynamic(light: NSColor(white: 0, alpha: 0.06),
                                              dark: NSColor(white: 0, alpha: 0.5))
    public static let thBorder = dynamic(light: gray(0xD1D5DB), dark: gray(0x4B5563))
    public static let tdBorder = dynamic(light: gray(0xE5E7EB), dark: gray(0x374151))
}
