//
//  CodePreviewRenderer.swift
//  QLAllKit
//
//  Renders source into a monospaced NSTextView with a line-number gutter.
//
//  There is deliberately no thumbnail counterpart. Shrunk to a Finder icon a
//  page of code is a grey smear that says nothing the filename did not already
//  say, so the Code group is preview-only.
//

import AppKit
import Foundation

/// Token colours. Kept separate from `Theme` because only this group needs
/// them, and a nine-field palette on the shared theme would be dead weight
/// everywhere else.
///
/// Every colour is a light/dark pair resolved at draw time, so a panel that
/// changes appearance re-colours itself without re-attributing the text.
struct CodePalette {
    let keyword: NSColor
    let type: NSColor
    let string: NSColor
    let number: NSColor
    let comment: NSColor
    let preprocessor: NSColor
    let special: NSColor

    /// Roughly Xcode's default themes — dark for dark mode, light for light —
    /// which is what most of these files were written in.
    static let adaptive = CodePalette(
        keyword: pair(light: 0x9B2393, dark: 0xFC5FA3),
        type: pair(light: 0x0B4F79, dark: 0x5DD8FF),
        string: pair(light: 0xC41A16, dark: 0xFC6A5D),
        number: pair(light: 0x1C00CF, dark: 0xD0BF69),
        comment: pair(light: 0x5D6C79, dark: 0x6C7986),
        preprocessor: pair(light: 0x643820, dark: 0xFD8F3F),
        special: pair(light: 0x326D74, dark: 0x67B7A4)
    )

    /// Log timestamps: teal, distinct from every severity colour so the time
    /// column and the trouble column never blur together.
    static let timestamp = pair(light: 0x0B7285, dark: 0x59CCC7)

    /// Log severities. Bright enough to find by scanning, not so bright the
    /// page becomes a christmas tree.
    static let fatal = pair(light: 0xC0392B, dark: 0xFF4D59)
    static let error = pair(light: 0xD32F2F, dark: 0xFF6B6B)
    static let warning = pair(light: 0xB26A00, dark: 0xFAC959)
    static let info = pair(light: 0x1565C0, dark: 0x73BFFC)
    static let debug = pair(light: 0x6E6E73, dark: 0x999EA6)
    static let trace = pair(light: 0x8E8E93, dark: 0x7A8087)

    private static func pair(light: UInt32, dark: UInt32) -> NSColor {
        Theme.Color(light: light, dark: dark).nsColor
    }

    static func color(for level: LogHighlighter.Level) -> NSColor {
        switch level {
        case .fatal: return fatal
        case .error: return error
        case .warning: return warning
        case .info: return info
        case .debug: return debug
        case .trace: return trace
        }
    }

    func color(for kind: TokenKind) -> NSColor? {
        switch kind {
        case .keyword: return keyword
        case .type: return type
        case .string: return string
        case .number: return number
        case .comment: return comment
        case .preprocessor: return preprocessor
        case .special: return special
        case .plain, .punctuation, .identifier: return nil
        }
    }
}

@MainActor
public final class CodePreviewRenderer: PreviewRenderer {
    private let theme = Theme.editor

    public init() {}

    /// What the background parse produced. Both payloads are plain `Sendable`
    /// data, so the whole read-sniff-decode-tokenise pipeline can run off the
    /// main actor and only view construction happens on it.
    private enum Parsed: Sendable {
        case table(TabularDocument)
        case code(CodeDocument, CodeHighlight)
    }

    public func prepare(url: URL) async throws -> PreviewContent {
        let parsed = try await Self.parse(url: url)
        let signposter = QLAllLog.signposter(.code)

        switch parsed {
        case .table(let tabular):
            let view = TabularTableView(document: tabular, theme: theme)
            return PreviewContent(view: view, preferredSize: PreviewContent.documentSize)
        case .code(let document, let highlight):
            let build = signposter.beginInterval("build view")
            let view = CodeReaderView(document: document, highlight: highlight, theme: theme)
            signposter.endInterval("build view", build)
            return PreviewContent(view: view, preferredSize: PreviewContent.documentSize)
        }
    }

    /// Read, sniff, decode and tokenise, off the main actor.
    ///
    /// `@concurrent` rather than a detached task: this stays a child of the
    /// preview's own task, so when Quick Look cancels the request — the user
    /// arrowed on — cancellation reaches the parse instead of the parse
    /// running to completion for a result nobody installs.
    ///
    /// CSV/TSV are claimed by this appex too: a delimited file reads
    /// far better as a table than as monospaced source. Any parse failure —
    /// or a "table" with only one column, which is really just a list — falls
    /// straight through to the plain source view.
    @concurrent
    private nonisolated static func parse(url: URL) async throws -> Parsed {
        let ext = url.pathExtension.lowercased()
        if ext == "csv" || ext == "tsv", let tabular = try? TabularDocument(url: url) {
            return .table(tabular)
        }
        try Task.checkCancellation()

        let signposter = QLAllLog.signposter(.code)
        let read = signposter.beginInterval("read")
        let document = try CodeDocument(url: url)
        signposter.endInterval("read", read)
        try Task.checkCancellation()

        let tokenize = signposter.beginInterval("tokenize")
        let highlight = CodeHighlight.compute(document)
        signposter.endInterval("tokenize", tokenize)
        return .code(document, highlight)
    }
}

// MARK: - View

@MainActor
final class CodeReaderView: ThemedBackgroundView {
    private let theme: Theme
    private let textView = NSTextView()
    private let scroll = NSScrollView()

    init(document: CodeDocument, highlight: CodeHighlight, theme: Theme) {
        self.theme = theme
        super.init(background: theme.background)

        configureTextView(document: document, highlight: highlight)
        MaterialBar.header(Self.headerText(for: document), theme: theme).install(over: scroll, in: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private static func headerText(for document: CodeDocument) -> String {
        var parts = [document.languageName, Human.count(document.lineCount, "line")]
        if document.encoding != .utf8 {
            parts.append(Human.encodingName(document.encoding))
        }
        if document.isTruncated {
            // Say which end was kept, because for a log it is the tail and for
            // source it is the head, and that changes how the reader reads it.
            let window = Human.bytes(CodeDocument.windowBytes)
            parts.append(document.isLogMode ? "showing the last \(window)" : "showing the first \(window)")
        }
        return Human.fields(parts)
    }

    private func configureTextView(document: CodeDocument, highlight: CodeHighlight) {
        let signposter = QLAllLog.signposter(.code)
        let attributes = signposter.beginInterval("attributes")
        let attributed = CodeAttributedBuilder.build(document, highlight: highlight, theme: theme)
        signposter.endInterval("attributes", attributes)

        // Do NOT set translatesAutoresizingMaskIntoConstraints = false here. An
        // NSScrollView's document view sizes itself: NSTextView calls
        // setFrameSize on itself as the layout manager produces lines, and
        // NSClipView never synthesises constraints for it. With the flag off the
        // Auto Layout engine owns the frame, finds no constraint mentioning the
        // text view, and fights the self-sizing on every pass.
        // `autoresizingMask = []` below is the correct pairing for a
        // non-wrapping document view.
        textView.isEditable = false
        textView.isSelectable = true
        // isRichText must stay true: setting it to false makes NSTextView strip
        // every attribute from the storage, which erased all syntax colouring.
        textView.drawsBackground = true
        textView.backgroundColor = theme.background.nsColor
        textView.textContainerInset = NSSize(width: 12, height: 12)
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.usesFindBar = false

        // Code does not wrap: a wrapped line breaks the correspondence between
        // screen rows and line numbers, and misaligns everything that was laid
        // out with spaces. Horizontal scrolling is the lesser evil. Prose —
        // a README with no extension, a `.txt` of paragraphs — is the
        // opposite case: nobody wants to scroll sideways through a sentence.
        // Nor through a minified bundle, which TextKit would also redraw
        // whole, one line half a megabyte long, on every scroll step.
        let wraps = document.isPlainProse || document.wrapsLongLines
        textView.isHorizontallyResizable = !wraps
        textView.isVerticallyResizable = true
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                  height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = wraps ? [.width] : []
        textView.textContainer?.widthTracksTextView = wraps
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.containerSize = NSSize(
            width: wraps ? 0 : CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.layoutManager?.allowsNonContiguousLayout = true

        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = !wraps
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = theme.background.nsColor
        // Before the text: outside the flipped clip view the text view grows
        // downwards and the preview would open on the last page.
        scroll.documentView = textView

        let install = signposter.beginInterval("text view")
        textView.textStorage?.setAttributedString(attributed)
        signposter.endInterval("text view", install)

        // The gutter is an NSRulerView so that AppKit keeps it in sync with
        // scrolling for free; drawing line numbers into the text view itself
        // would mean re-laying them out on every scroll event.
        let gutter = LineNumberGutter(scrollView: scroll, theme: theme)
        scroll.verticalRulerView = gutter
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
    }
}

extension CodeDocument {
    var isLogMode: Bool {
        if case .log = mode { return true }
        return false
    }

    /// Text we recognise no grammar for and that is not a log: paragraphs,
    /// which should wrap like paragraphs.
    var isPlainProse: Bool {
        if case .plain = mode { return true }
        return false
    }
}

// MARK: - Gutter

/// Line numbers down the left edge.
@MainActor
final class LineNumberGutter: NSRulerView {
    private let theme: Theme
    private let font: NSFont

    /// UTF-16 offsets of every line start, computed once. The text is immutable
    /// for the lifetime of the preview, so this never needs invalidating.
    /// `drawHashMarksAndLabels` used to count "\n" from 0 to the first visible
    /// character on every draw — O(n) per scroll tick on a 20k-line file.
    private var lineStarts: [Int] = [0]
    private var indexedLength = -1

    init(scrollView: NSScrollView, theme: Theme) {
        self.theme = theme
        self.font = NSFont.monospacedSystemFont(ofSize: 13,
                                                weight: .regular)
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = scrollView.documentView
        // Wide enough for the last line number: a fixed 48 pt clipped six
        // digits. The text is installed before the gutter is created.
        var thickness: CGFloat = 48
        if let text = (clientView as? NSTextView)?.textStorage?.mutableString {
            ensureLineIndex(text)
            let widest = String(repeating: "8", count: String(lineStarts.count).count) as NSString
            thickness = max(thickness, (widest.size(withAttributes: [.font: font]).width + 20).rounded(.up))
        }
        ruleThickness = thickness
    }

    private func ensureLineIndex(_ text: NSString) {
        guard text.length != indexedLength else { return }
        var starts: [Int] = [0]
        starts.reserveCapacity(text.length / 40 + 1)
        var index = 0
        while index < text.length {
            let next = NSMaxRange(text.lineRange(for: NSRange(location: index, length: 0)))
            if next <= index { break }
            if next < text.length { starts.append(next) }
            index = next
        }
        lineStarts = starts
        indexedLength = text.length
    }

    /// 1-based line number containing `location` (binary search over lineStarts).
    private func lineNumber(at location: Int) -> Int {
        var low = 0, high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= location { low = mid } else { high = mid - 1 }
        }
        return low + 1
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView = clientView as? NSTextView,
              let layoutManager = textView.layoutManager,
              let container = textView.textContainer
        else { return }

        // Clip to the ruler strip. `drawHashMarksAndLabels(in:)` is handed a rect
        // that is *not* confined to `ruleThickness` — measured at the full scroll
        // width — and AppKit does not clip the subclass drawing to the ruler's own
        // bounds either. Filling it raw painted the background straight over the
        // text view, which is why the code pane rendered empty while the line
        // numbers, drawn a few lines further down, kept showing up.
        theme.background.nsColor.setFill()
        rect.intersection(bounds).fill()

        // The storage's own string, not `textView.string`, which bridges a
        // copy of the whole document on every scroll tick.
        guard let text = textView.textStorage?.mutableString else { return }
        let inset = textView.textContainerInset.height
        let relativePoint = convert(NSPoint.zero, from: textView)
        let visible = scrollView?.contentView.bounds ?? .zero

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: theme.secondary.withAlpha(0.55).nsColor
        ]

        // Walk only the glyphs actually on screen. On a 20k line file this is
        // the difference between a smooth scroll and a stutter.
        let glyphRange = layoutManager.glyphRange(forBoundingRect: visible, in: container)
        let characterRange = layoutManager.characterRange(forGlyphRange: glyphRange,
                                                          actualGlyphRange: nil)

        ensureLineIndex(text)
        var lineNumber = lineNumber(at: characterRange.location)

        var index = characterRange.location
        let end = NSMaxRange(characterRange)

        while index < end || (index == end && index == characterRange.location) {
            let lineRange = text.lineRange(for: NSRange(location: index, length: 0))
            // At the very end of the text the glyph index equals the glyph
            // count, and asking for its line fragment raises.
            let glyph = layoutManager.glyphIndexForCharacter(at: lineRange.location)
            guard glyph < layoutManager.numberOfGlyphs else { break }
            var effective = NSRange()
            let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &effective)

            let label = "\(lineNumber)" as NSString
            let size = label.size(withAttributes: attributes)
            let y = relativePoint.y + inset + fragment.minY + (fragment.height - size.height) / 2
            label.draw(at: NSPoint(x: ruleThickness - size.width - 8, y: y),
                       withAttributes: attributes)

            lineNumber += 1
            let next = NSMaxRange(lineRange)
            if next <= index { break }
            index = next
        }
    }
}
