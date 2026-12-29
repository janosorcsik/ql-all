import AppKit
import Foundation

/// Draws backgrounds TextKit has no attribute for (`.backgroundColor` only
/// paints glyph-tight, full-line-height rectangles): code block bands, quote
/// bars, inline code chips and rules.
///
/// TextKit 1 only: build the view with `NSTextView(frame:textContainer:)`;
/// plain `NSTextView()` opts into TextKit 2 and never consults this class.
public final class BlockBackgroundLayoutManager: NSLayoutManager {

    private let blockPaddingY = Design.Space.s

    override public func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        if let storage = textStorage, let container = textContainers.first {
            let chars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
            drawBlockBands(storage: storage, container: container, chars: chars, origin: origin)
            drawQuoteBars(storage: storage, container: container, chars: chars, origin: origin)
            drawInlineChips(storage: storage, container: container, chars: chars, origin: origin)
            drawRules(storage: storage, container: container, chars: chars, origin: origin)
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }

    /// Uses line fragments, not glyph rects (a newline-only fragment has none).
    /// Fragments include paragraph spacing, which is swapped for even padding.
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
            NSBezierPath(roundedRect: band, xRadius: Design.Radius.block, yRadius: Design.Radius.block).fill()
        }
    }

    /// A bar runs through paragraph gaps inside one quote, so it reads as one line.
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

        let width = Design.Space.xxs
        for (level, ranges) in runs {
            let x = origin.x + container.lineFragmentPadding + CGFloat(level) * Design.indent
            for range in ranges {
                (storage.attribute(.qlQuoteTint, at: range.location, effectiveRange: nil) as? NSColor
                    ?? Design.separator).setFill()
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
                let bar = NSRect(x: x, y: origin.y + top + leading, width: width,
                                 height: max(0, bottom - top - leading - trailing))
                NSBezierPath(roundedRect: bar, xRadius: width / 2, yRadius: width / 2).fill()
            }
        }
    }

    /// Horizontal overhang past the text on each side.
    public static func chipPadding(for font: NSFont) -> CGFloat {
        (font.pointSize * 0.28).rounded()
    }

    /// Height comes from the font's cap height, so chips ignore line spacing.
    private func drawInlineChips(storage: NSTextStorage, container: NSTextContainer,
                                 chars: NSRange, origin: NSPoint) {
        var drawn = Set<Int>()
        let all = NSRange(location: 0, length: storage.length)
        storage.enumerateAttribute(.qlInlineChip, in: chars) { value, visible, _ in
            guard let color = value as? NSColor else { return }
            var full = NSRange()
            _ = storage.attribute(.qlInlineChip, at: visible.location,
                                  longestEffectiveRange: &full, in: all)
            guard full.length > 0, drawn.insert(full.location).inserted,
                  let font = storage.attribute(.font, at: full.location, effectiveRange: nil) as? NSFont
            else { return }

            // The room made after the run belongs to what follows, not to it.
            let trailing = (storage.attribute(.kern, at: NSMaxRange(full) - 1,
                                              effectiveRange: nil) as? NSNumber)
                .map { CGFloat($0.doubleValue) } ?? 0
            let padX = Self.chipPadding(for: font)
            let padY = (font.pointSize * 0.36).rounded()
            let glyphs = glyphRange(forCharacterRange: full, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return }

            color.setFill()
            enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, lineGlyphs, _ in
                let piece = NSIntersectionRange(lineGlyphs, glyphs)
                guard piece.length > 0 else { return }
                // Glyph positions: a bounding rect would include the kern before the run.
                let startsRun = piece.location == glyphs.location
                let endsRun = NSMaxRange(piece) == NSMaxRange(glyphs)
                let left = fragment.minX + self.location(forGlyphAt: piece.location).x
                var right: CGFloat
                if NSMaxRange(piece) < NSMaxRange(lineGlyphs) {
                    right = fragment.minX + self.location(forGlyphAt: NSMaxRange(piece)).x
                } else {
                    right = self.lineFragmentUsedRect(forGlyphAt: piece.location, effectiveRange: nil).maxX
                }
                if endsRun { right -= trailing }
                guard right > left else { return }
                let baseline = fragment.minY + self.location(forGlyphAt: piece.location).y
                let padLeft = startsRun ? padX : 0
                let padRight = endsRun ? padX : 0
                let chip = NSRect(x: origin.x + left - padLeft,
                                  y: origin.y + baseline - font.capHeight - padY,
                                  width: right - left + padLeft + padRight,
                                  height: font.capHeight + 2 * padY)
                let radius = min(Design.Radius.chip, chip.height / 2)
                NSBezierPath(roundedRect: chip, xRadius: radius, yRadius: radius).fill()
            }
        }
    }

    private func drawRules(storage: NSTextStorage, container: NSTextContainer,
                           chars: NSRange, origin: NSPoint) {
        storage.enumerateAttribute(.qlRule, in: chars) { value, range, _ in
            guard value != nil else { return }
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return }
            let used = lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            let indent = (storage.attribute(.paragraphStyle, at: range.location,
                                            effectiveRange: nil) as? NSParagraphStyle)?.headIndent ?? 0
            let left = origin.x + container.lineFragmentPadding + indent
            let right = origin.x + container.size.width - container.lineFragmentPadding
            guard right > left else { return }
            let line = Design.hairline
            Design.separator.setFill()
            NSRect(x: left, y: origin.y + used.midY - line / 2, width: right - left, height: line).fill()
        }
    }

    override public func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>,
                                                 count rectCount: Int,
                                                 forCharacterRange charRange: NSRange,
                                                 color: NSColor) {
        // Already painted as a band; again would double a translucent tint under the text.
        if let storage = textStorage,
           charRange.location < storage.length,
           storage.attribute(.qlBlockBackground, at: charRange.location, effectiveRange: nil) != nil {
            return
        }
        super.fillBackgroundRectArray(rectArray, count: rectCount,
                                      forCharacterRange: charRange, color: color)
    }
}

extension NSAttributedString.Key {
    /// Paints the run's `.backgroundColor` as a full-width rounded band.
    public static let qlBlockBackground = NSAttributedString.Key("QLAllBlockBackground")

    /// `[Int]`: the quote nesting levels a run sits in, one bar each.
    public static let qlBlockquoteLevels = NSAttributedString.Key("QLAllBlockquoteLevels")

    /// `NSColor` of the chip behind inline code.
    public static let qlInlineChip = NSAttributedString.Key("QLAllInlineChip")

    /// `NSColor` of an alert's quote bar; plain quotes use the separator.
    public static let qlQuoteTint = NSAttributedString.Key("QLAllQuoteTint")

    public static let qlRule = NSAttributedString.Key("QLAllRule")
}

