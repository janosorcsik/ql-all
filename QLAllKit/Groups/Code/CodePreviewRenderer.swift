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
struct CodePalette {
    let keyword: NSColor
    let type: NSColor
    let string: NSColor
    let number: NSColor
    let comment: NSColor
    let preprocessor: NSColor
    let special: NSColor

    /// Roughly Xcode's default dark theme, which is what most of these files
    /// were written in.
    static let dark = CodePalette(
        keyword: NSColor(srgbRed: 0.98, green: 0.42, blue: 0.64, alpha: 1),
        type: NSColor(srgbRed: 0.53, green: 0.84, blue: 0.82, alpha: 1),
        string: NSColor(srgbRed: 0.99, green: 0.42, blue: 0.35, alpha: 1),
        number: NSColor(srgbRed: 0.84, green: 0.73, blue: 1.00, alpha: 1),
        comment: NSColor(srgbRed: 0.42, green: 0.48, blue: 0.42, alpha: 1),
        preprocessor: NSColor(srgbRed: 0.99, green: 0.66, blue: 0.44, alpha: 1),
        special: NSColor(srgbRed: 0.40, green: 0.75, blue: 0.99, alpha: 1)
    )

    /// Log timestamps: teal, distinct from every severity colour so the time
    /// column and the trouble column never blur together.
    static let timestamp = NSColor(srgbRed: 0.35, green: 0.80, blue: 0.78, alpha: 1)

    /// Log severities. Bright enough to find by scanning, not so bright the
    /// page becomes a christmas tree.
    static let fatal = NSColor(srgbRed: 1.00, green: 0.30, blue: 0.35, alpha: 1)
    static let error = NSColor(srgbRed: 1.00, green: 0.42, blue: 0.42, alpha: 1)
    static let warning = NSColor(srgbRed: 0.98, green: 0.79, blue: 0.35, alpha: 1)
    static let info = NSColor(srgbRed: 0.45, green: 0.75, blue: 0.99, alpha: 1)
    static let debug = NSColor(srgbRed: 0.60, green: 0.62, blue: 0.65, alpha: 1)
    static let trace = NSColor(srgbRed: 0.48, green: 0.50, blue: 0.53, alpha: 1)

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
        // CSV/TSV are claimed by this appex too (§9.7): a delimited file
        // reads far better as a table than as monospaced source. Any parse
        // failure — or a "table" with only one column, which is really just
        // a list — falls straight through to the plain source view below.
        let ext = url.pathExtension.lowercased()
        let wantsTable = ext == "csv" || ext == "tsv"

        let signposter = QLAllLog.signposter(.code)
        let parsed = try await Task.detached(priority: .userInitiated) { () -> Parsed in
            if wantsTable, let tabular = try? TabularDocument(url: url) {
                return .table(tabular)
            }
            let read = signposter.beginInterval("read")
            let document = try CodeDocument(url: url)
            signposter.endInterval("read", read)
            let tokenize = signposter.beginInterval("tokenize")
            let highlight = CodeHighlight.compute(document)
            signposter.endInterval("tokenize", tokenize)
            return .code(document, highlight)
        }.value

        switch parsed {
        case .table(let tabular):
            let view = TabularTableView(document: tabular, theme: theme)
            return PreviewContent(view: view, preferredSize: CGSize(width: 820, height: 600))
        case .code(let document, let highlight):
            let build = signposter.beginInterval("build view")
            let view = CodeReaderView(document: document, highlight: highlight, theme: theme)
            signposter.endInterval("build view", build)
            return PreviewContent(view: view, preferredSize: CGSize(width: 900, height: 640))
        }
    }
}

// MARK: - View

@MainActor
final class CodeReaderView: NSView {
    private let theme: Theme
    private let textView = NSTextView()
    private let scroll = NSScrollView()

    init(document: CodeDocument, highlight: CodeHighlight, theme: Theme) {
        self.theme = theme
        super.init(frame: .zero)

        wantsLayer = true
        layer?.backgroundColor = theme.background.cgColor

        let header = makeHeader(for: document)
        addSubview(header)
        configureTextView(document: document, highlight: highlight)
        addSubview(scroll)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),

            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func makeHeader(for document: CodeDocument) -> NSView {
        var parts = [document.languageName, "\(document.lineCount) lines"]
        if document.encoding != .utf8 {
            parts.append(Self.encodingName(document.encoding))
        }
        if document.isTruncated {
            // Say which end was kept, because for a log it is the tail and for
            // source it is the head, and that changes how the reader reads it.
            parts.append(document.isLogMode ? "showing tail" : "truncated")
        }

        let label = NSTextField(labelWithString: parts.joined(separator: "  ·  "))
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = theme.secondary.nsColor
        label.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor,
                                            constant: -16),
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8)
        ])
        return container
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
        // out with spaces. Horizontal scrolling is the lesser evil.
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                  height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = []
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.containerSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.layoutManager?.allowsNonContiguousLayout = true

        let install = signposter.beginInterval("text view")
        textView.textStorage?.setAttributedString(attributed)
        signposter.endInterval("text view", install)

        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerKnobStyle = .light
        scroll.drawsBackground = true
        scroll.backgroundColor = theme.background.nsColor
        scroll.documentView = textView

        // The gutter is an NSRulerView so that AppKit keeps it in sync with
        // scrolling for free; drawing line numbers into the text view itself
        // would mean re-laying them out on every scroll event.
        let gutter = LineNumberGutter(scrollView: scroll, theme: theme)
        scroll.verticalRulerView = gutter
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
    }

    private static func encodingName(_ encoding: String.Encoding) -> String {
        switch encoding {
        case .utf8: return "UTF-8"
        case .utf16, .utf16LittleEndian, .utf16BigEndian: return "UTF-16"
        case .windowsCP1252: return "Windows-1252"
        case .isoLatin1: return "Latin-1"
        case .ascii: return "ASCII"
        default: return "CP437"
        }
    }
}

private extension CodeDocument {
    var isLogMode: Bool {
        if case .log = mode { return true }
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
        self.font = NSFont.monospacedSystemFont(ofSize: theme.monospaceSize - 1,
                                                weight: .regular)
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = scrollView.documentView
        ruleThickness = 48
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

        let text = textView.string as NSString
        let inset = textView.textContainerInset.height
        let relativePoint = convert(NSPoint.zero, from: textView)
        let visible = scrollView?.contentView.bounds ?? .zero

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: theme.secondary.nsColor.withAlphaComponent(0.55)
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
            var effective = NSRange()
            let fragment = layoutManager.lineFragmentRect(
                forGlyphAt: layoutManager.glyphIndexForCharacter(at: lineRange.location),
                effectiveRange: &effective
            )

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
