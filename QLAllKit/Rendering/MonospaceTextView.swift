import AppKit

/// A scrollable, read-only, monospaced text view.
///
/// This is the shared preview surface for the text-shaped groups: NFO now, and
/// later source code, logs, subtitles and Markdown. Deliberately AppKit + TextKit
/// rather than a web view — see docs/06-ARCHITECTURE-PLAN.md §1: rendering natively
/// is what lets the *same* renderer also produce a thumbnail.
@MainActor
public final class MonospaceTextView: NSScrollView {

    /// The text view. Exposed so callers can tweak selection or scroll to a line.
    public let textView: NoSmoothingTextView

    /// - Parameters:
    ///   - attributedText: Fully styled content. Callers own the styling so that a
    ///     syntax highlighter can supply per-token colours.
    ///   - theme: Supplies the canvas colour and the exact line metrics.
    ///   - wraps: `false` keeps hard columns and scrolls horizontally. Required for
    ///     ASCII art and logs, where a wrapped line destroys the layout.
    public init(attributedText: NSAttributedString, theme: Theme, wraps: Bool) {
        let container = NSTextContainer()
        container.lineFragmentPadding = 0
        if wraps {
            container.widthTracksTextView = true
        } else {
            container.widthTracksTextView = false
            container.size = CGSize(width: CGFloat.greatestFiniteMagnitude,
                                    height: CGFloat.greatestFiniteMagnitude)
        }

        let layoutManager = NSLayoutManager()
        layoutManager.addTextContainer(container)
        let storage = NSTextStorage(attributedString: attributedText)
        storage.addLayoutManager(layoutManager)

        textView = NoSmoothingTextView(frame: .zero, textContainer: container)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.drawsBackground = true
        textView.backgroundColor = theme.background.nsColor
        textView.insertionPointColor = theme.foreground.nsColor
        textView.textContainerInset = CGSize(width: 12, height: 12)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = !wraps
        textView.autoresizingMask = wraps ? [.width] : []
        textView.minSize = .zero
        textView.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude,
                                  height: CGFloat.greatestFiniteMagnitude)
        // Selecting text is useful; the system's find bar is not available to us.
        textView.usesFindBar = false
        textView.allowsUndo = false

        super.init(frame: .zero)
        documentView = textView
        hasVerticalScroller = true
        hasHorizontalScroller = !wraps
        autohidesScrollers = true
        drawsBackground = true
        backgroundColor = theme.background.nsColor
        // Quick Look panels are dark-chrome; a light scroller would stand out.
        scrollerKnobStyle = .light
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }
}

/// An `NSTextView` that turns off font smoothing.
///
/// Box-drawing and block glyphs (U+2500–U+259F) are meant to tile seamlessly.
/// With subpixel antialiasing the edge pixels of adjacent glyphs blend towards the
/// background and a faint seam appears between them, which is very visible in a
/// wall of ▓ and ═ characters. QuickNFO solves this in CSS with
/// `-webkit-font-smoothing: none`; this is the AppKit equivalent.
@MainActor
public final class NoSmoothingTextView: NSTextView {
    /// Set to `false` to keep normal smoothing, e.g. for prose.
    public var disablesFontSmoothing = true

    public override func draw(_ dirtyRect: NSRect) {
        if disablesFontSmoothing, let context = NSGraphicsContext.current?.cgContext {
            context.setShouldSmoothFonts(false)
            context.setShouldSubpixelPositionFonts(false)
            context.setShouldSubpixelQuantizeFonts(false)
        }
        super.draw(dirtyRect)
    }
}

// MARK: - Building attributed text

@MainActor
public enum MonospaceText {

    /// Styles plain lines as a single monospaced run with exact, integral line
    /// height so that block glyphs tile without seams.
    public static func attributed(
        lines: [String],
        theme: Theme,
        fontSize: CGFloat? = nil
    ) -> NSAttributedString {
        let font = theme.nsFont(size: fontSize)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byClipping
        style.lineSpacing = 0
        style.paragraphSpacing = 0
        style.paragraphSpacingBefore = 0
        // Pin min == max so AppKit cannot round individual lines differently,
        // which would show up as a wobbling seam down a column of ║ glyphs.
        let height = (font.ascender - font.descender + font.leading).rounded(.up)
        style.minimumLineHeight = height
        style.maximumLineHeight = height
        style.lineHeightMultiple = theme.lineHeightMultiple

        return NSAttributedString(
            string: lines.joined(separator: "\n"),
            attributes: [
                .font: font,
                .foregroundColor: theme.foreground.nsColor,
                .paragraphStyle: style,
                // Zero tracking: any letter spacing breaks horizontal tiling.
                .kern: 0,
                .ligature: 0,
            ]
        )
    }
}
