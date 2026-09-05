import AppKit
import Foundation

/// Draws `.backgroundColor` runs as full-width bands instead of glyph-tight ones.
///
/// TextKit's background colour is a *character* attribute: it paints exactly the
/// glyphs it covers and nothing else. For inline code that is precisely right —
/// the tint should hug the words. For a fenced code block it is wrong, and
/// visibly so: the paragraph's head indent stays unpainted on the left, every
/// short line stops its tint where the text stops, and the result is a ragged
/// stack of stripes rather than one block.
///
/// There is no border or block-background attribute in TextKit to reach for, so
/// the fix is here: runs additionally tagged with ``NSAttributedString/Key/qlBlockBackground``
/// get their fill rectangles widened to the whole text container before they are
/// painted. Untagged runs fall through to the stock behaviour untouched, which
/// is what keeps inline code — same colour, same attribute — glyph-tight.
///
/// Requires TextKit 1. An `NSTextView` only uses an `NSLayoutManager` when it is
/// built around one explicitly (`NSTextView(frame:textContainer:)`); the plain
/// `NSTextView()` initialiser opts into TextKit 2, where this class is never
/// consulted.
public final class BlockBackgroundLayoutManager: NSLayoutManager {

    /// Padding added around a block band, in points.
    ///
    /// Only horizontal: growing the band vertically would need the neighbouring
    /// line fragments' geometry to avoid overlapping the prose above and below,
    /// and the paragraph spacing already carved out that gap.
    private let horizontalInset: CGFloat = 0

    override public func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        // Block bands first, from line-fragment geometry rather than glyph
        // rectangles: a fragment that holds nothing but a newline has no glyph
        // rect at all, so painting per attribute run left an unpainted stripe
        // through every blank line of a code block. Fragment rects also include
        // the paragraph spacing below the line, which is what makes adjacent
        // lines meet without a hairline gap.
        if let storage = textStorage, let container = textContainers.first {
            let padding = container.lineFragmentPadding
            let left = origin.x + padding + horizontalInset
            let width = container.size.width - 2 * (padding + horizontalInset)
            if width > 0 {
                let chars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
                storage.enumerateAttribute(.qlBlockBackground, in: chars) { value, range, _ in
                    guard value != nil,
                          let color = storage.attribute(.backgroundColor, at: range.location,
                                                        effectiveRange: nil) as? NSColor
                    else { return }
                    let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                    color.setFill()
                    enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in
                        var band = rect.offsetBy(dx: origin.x, dy: origin.y)
                        band.origin.x = left
                        band.size.width = width
                        band.fill()
                    }
                }
            }
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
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
        super.fillBackgroundRectArray(rectArray, count: rectCount,
                                      forCharacterRange: charRange, color: color)
    }
}

extension NSAttributedString.Key {
    /// Marks a run whose `.backgroundColor` should be painted edge to edge.
    ///
    /// Carried as a separate key rather than a distinct colour so that block and
    /// inline code can keep sharing one tint.
    public static let qlBlockBackground = NSAttributedString.Key("QLAllBlockBackground")
}
