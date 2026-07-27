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

    /// The origin `drawBackground(forGlyphRange:at:)` was handed.
    ///
    /// `fillBackgroundRectArray` receives rectangles already offset by it but is
    /// not told what it was, and the replacement rectangles have to be built in
    /// the same space. So it is stashed on the way through.
    private var lastDrawingOrigin: NSPoint = .zero

    override public func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        lastDrawingOrigin = origin
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }

    override public func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>,
                                                 count rectCount: Int,
                                                 forCharacterRange charRange: NSRange,
                                                 color: NSColor) {
        guard rectCount > 0,
              let storage = textStorage,
              charRange.location < storage.length,
              storage.attribute(.qlBlockBackground, at: charRange.location,
                                effectiveRange: nil) != nil,
              // One container per manager here; asking for the container of a
              // given glyph would force layout in the middle of drawing.
              let container = textContainers.first
        else {
            super.fillBackgroundRectArray(rectArray, count: rectCount,
                                          forCharacterRange: charRange, color: color)
            return
        }

        let padding = container.lineFragmentPadding
        let left = lastDrawingOrigin.x + padding + horizontalInset
        let width = container.size.width - 2 * (padding + horizontalInset)
        guard width > 0 else {
            super.fillBackgroundRectArray(rectArray, count: rectCount,
                                          forCharacterRange: charRange, color: color)
            return
        }

        color.setFill()
        for index in 0..<rectCount {
            var rect = rectArray[index]
            rect.origin.x = left
            rect.size.width = width
            rect.fill()
        }
    }
}

extension NSAttributedString.Key {
    /// Marks a run whose `.backgroundColor` should be painted edge to edge.
    ///
    /// Carried as a separate key rather than a distinct colour so that block and
    /// inline code can keep sharing one tint.
    public static let qlBlockBackground = NSAttributedString.Key("QLAllBlockBackground")
}
