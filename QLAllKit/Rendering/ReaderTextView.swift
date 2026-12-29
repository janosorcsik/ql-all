import AppKit

/// The one read-only text surface every text-shaped preview scrolls: code,
/// Markdown, NFO art, books. One setup, so the margins, scrolling and link
/// behaviour cannot drift apart between groups.
///
/// Built on an explicit TextKit 1 stack: `NSTextView()` opts into TextKit 2,
/// which never consults a custom layout manager (Markdown's block bands) and
/// falls back to TextKit 1 mid-layout the first time anyone asks for one.
@MainActor
public final class ReaderTextView: NSTextView {

    public enum Measure {
        /// Prose: wraps, at most `Design.readingWidth` wide, centred.
        case column
        /// Wraps to the full width, inside the page margin.
        case page
        /// Hard lines; long ones scroll sideways (code, art).
        case unwrapped
    }

    public let measure: Measure

    /// Off for block-drawing art, where smoothing leaves seams between glyphs.
    public var smoothsFonts = true

    /// ⌘+ / ⌘− / ⌘0 as `1`, `-1`, `0`, when the owner wants them.
    public var onTextSize: ((Int) -> Void)?

    /// Wrapped in its scroll view; add this, not the text view.
    public var scrollView: NSScrollView { enclosingScrollView ?? ownScrollView! }

    /// The scroll view owns the text view, not the other way round. Held only
    /// until it has a superview, or the pair keep each other alive forever.
    private var ownScrollView: NSScrollView?

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { ownScrollView = nil }
    }

    /// A text view built on a container does not own its storage; something must.
    private let storage = NSTextStorage()

    public init(measure: Measure, background: Theme.Color, inset: NSSize? = nil) {
        self.measure = measure
        // Draws code bands, quote bars, chips and rules; plain text falls through.
        let layoutManager = BlockBackgroundLayoutManager()
        let wraps = measure != .unwrapped
        let container = NSTextContainer(size: NSSize(
            width: wraps ? 0 : CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = wraps
        container.lineFragmentPadding = 0
        // Lay out what is looked at, not the whole document behind the first page.
        layoutManager.allowsNonContiguousLayout = true
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        super.init(frame: .zero, textContainer: container)

        isEditable = false
        isSelectable = true
        // Must stay rich: plain text strips every attribute from the storage.
        isRichText = true
        drawsBackground = true
        backgroundColor = background.nsColor
        textContainerInset = inset ?? NSSize(width: Design.Margin.page, height: Design.Margin.page)
        isAutomaticLinkDetectionEnabled = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        usesFindBar = false
        allowsUndo = false
        displaysLinkToolTips = true
        linkTextAttributes = [
            .foregroundColor: NSColor.linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]

        // Without all of these the view stays the size of its clip view and
        // the pane refuses to scroll. No `translatesAutoresizingMaskIntoConstraints`:
        // a document view sizes itself.
        minSize = .zero
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        isVerticallyResizable = true
        isHorizontallyResizable = !wraps
        autoresizingMask = wraps ? [.width] : []

        let scrollView = NSScrollView()
        ownScrollView = scrollView
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = !wraps
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = background.nsColor
        // Into the flipped clip view before any text goes in, or the view
        // grows downwards from a fixed top and opens on the last page.
        scrollView.documentView = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    public func setText(_ text: NSAttributedString) {
        textStorage?.setAttributedString(text)
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard measure == .column else { return }
        let inset = max(Design.Margin.column, (newSize.width - Design.readingWidth) / 2)
        if abs(textContainerInset.width - inset) > 0.5 {
            textContainerInset = NSSize(width: inset, height: textContainerInset.height)
        }
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let onTextSize,
              // ⇧ too: on most layouts "+" is a shifted key.
              event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.shift) == .command,
              let key = event.charactersIgnoringModifiers else {
            return super.performKeyEquivalent(with: event)
        }
        switch key {
        case "+", "=": onTextSize(1)
        case "-": onTextSize(-1)
        case "0": onTextSize(0)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    public override func draw(_ dirtyRect: NSRect) {
        if !smoothsFonts, let context = NSGraphicsContext.current?.cgContext {
            context.setShouldSmoothFonts(false)
            context.setShouldSubpixelPositionFonts(false)
            context.setShouldSubpixelQuantizeFonts(false)
        }
        super.draw(dirtyRect)
    }
}

// MARK: - Monospaced art

public enum MonospaceText {

    /// Plain lines as one monospaced run with an exact, integral line height,
    /// so block glyphs tile without seams.
    @MainActor
    public static func attributed(lines: [String], theme: Theme) -> NSAttributedString {
        let font = theme.nsFont()
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byClipping
        // min == max, or AppKit rounds lines differently and a column of ║ wobbles.
        let height = Design.lineHeight(of: font)
        style.minimumLineHeight = height
        style.maximumLineHeight = height
        return NSAttributedString(
            string: lines.joined(separator: "\n"),
            attributes: [
                .font: font,
                .foregroundColor: theme.foreground.nsColor,
                .paragraphStyle: style,
                .kern: 0,
                .ligature: 0,
            ]
        )
    }
}
