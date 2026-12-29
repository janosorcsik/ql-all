import AppKit
import Foundation

/// Token colours: light/dark pairs resolved at draw time.
struct CodePalette {
    let keyword: NSColor
    let type: NSColor
    let string: NSColor
    let number: NSColor
    let comment: NSColor
    let preprocessor: NSColor
    let special: NSColor

    /// Roughly Xcode's default light and dark themes.
    static let adaptive = CodePalette(
        keyword: pair(light: 0x9B2393, dark: 0xFC5FA3),
        type: pair(light: 0x0B4F79, dark: 0x5DD8FF),
        string: pair(light: 0xC41A16, dark: 0xFC6A5D),
        number: pair(light: 0x1C00CF, dark: 0xD0BF69),
        comment: pair(light: 0x5D6C79, dark: 0x6C7986),
        preprocessor: pair(light: 0x643820, dark: 0xFD8F3F),
        special: pair(light: 0x326D74, dark: 0x67B7A4)
    )

    /// Distinct from every severity colour.
    static let timestamp = NSColor.systemTeal

    static let fatal = NSColor.systemRed
    static let error = NSColor.systemRed
    static let warning = NSColor.systemOrange
    static let info = NSColor.systemBlue
    static let debug = NSColor.secondaryLabelColor
    static let trace = NSColor.tertiaryLabelColor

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

    func color(for kind: TokenKind) -> NSColor {
        switch kind {
        case .keyword: return keyword
        case .type: return type
        case .string: return string
        case .number: return number
        case .comment: return comment
        case .preprocessor: return preprocessor
        case .special: return special
        }
    }
}

@MainActor
public final class CodePreviewRenderer: PreviewRenderer {
    private let theme = Theme.editor

    public init() {}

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

    /// `@concurrent` rather than a detached task so Quick Look's cancellation
    /// reaches the parse. CSV/TSV that fail to parse as a table fall through
    /// to the source view.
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

    init(document: CodeDocument, highlight: CodeHighlight, theme: Theme) {
        super.init(background: theme.background)

        let signposter = QLAllLog.signposter(.code)
        let attributes = signposter.beginInterval("attributes")
        let attributed = CodeAttributedBuilder.build(document, highlight: highlight, theme: theme)
        signposter.endInterval("attributes", attributes)

        // Code does not wrap, so rows match line numbers.
        let wraps = document.isPlainProse || document.wrapsLongLines
        let text = ReaderTextView(measure: wraps ? .page : .unwrapped,
                                  background: theme.background,
                                  inset: NSSize(width: Design.Margin.chrome, height: Design.Margin.chrome))
        let install = signposter.beginInterval("text view")
        text.setText(attributed)
        signposter.endInterval("text view", install)

        let scroll = text.scrollView
        scroll.verticalRulerView = LineNumberGutter(scrollView: scroll, theme: theme)
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true

        MaterialBar.header(Self.headerText(for: document)).install(over: scroll, in: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private static func headerText(for document: CodeDocument) -> String {
        var parts = [document.languageName, Human.count(document.lineCount, "line")]
        if document.encoding != .utf8 {
            parts.append(Human.encodingName(document.encoding))
        }
        if document.isTruncated {
            let window = Human.bytes(CodeDocument.windowBytes)
            parts.append(document.isLogMode ? "showing the last \(window)" : "showing the first \(window)")
        }
        return Human.fields(parts)
    }
}

extension CodeDocument {
    var isLogMode: Bool {
        if case .log = mode { return true }
        return false
    }

    var isPlainProse: Bool {
        if case .plain = mode { return true }
        return false
    }
}

// MARK: - Gutter

@MainActor
final class LineNumberGutter: NSRulerView {
    private let theme: Theme
    private let font: NSFont

    /// UTF-16 offsets of every line start, so drawing needn't rescan the text.
    private var lineStarts: [Int] = [0]
    private var indexedLength = -1

    init(scrollView: NSScrollView, theme: Theme) {
        self.theme = theme
        self.font = Design.mono(Design.TypeSize.ui)
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = scrollView.documentView
        var thickness = Design.Space.xxl
        if let text = (clientView as? NSTextView)?.textStorage?.mutableString {
            ensureLineIndex(text)
            let widest = String(repeating: "8", count: String(lineStarts.count).count) as NSString
            thickness = max(thickness, (widest.size(withAttributes: [.font: font]).width + Design.Space.m + Design.Space.xs).rounded(.up))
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

    /// 1-based.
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

        // AppKit passes a rect spanning the full scroll width and does not clip,
        // so filling it raw paints over the text view.
        theme.background.nsColor.setFill()
        rect.intersection(bounds).fill()

        // Not `textView.string`, which copies the whole document per draw.
        guard let text = textView.textStorage?.mutableString else { return }
        let inset = textView.textContainerInset.height
        let relativePoint = convert(NSPoint.zero, from: textView)
        let visible = scrollView?.contentView.bounds ?? .zero

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.tertiaryLabelColor
        ]

        let glyphRange = layoutManager.glyphRange(forBoundingRect: visible, in: container)
        let characterRange = layoutManager.characterRange(forGlyphRange: glyphRange,
                                                          actualGlyphRange: nil)

        ensureLineIndex(text)
        var lineNumber = lineNumber(at: characterRange.location)

        var index = characterRange.location
        let end = NSMaxRange(characterRange)

        while index < end || (index == end && index == characterRange.location) {
            let lineRange = text.lineRange(for: NSRange(location: index, length: 0))
            // At the end of the text, asking for this line fragment raises.
            let glyph = layoutManager.glyphIndexForCharacter(at: lineRange.location)
            guard glyph < layoutManager.numberOfGlyphs else { break }
            var effective = NSRange()
            let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &effective)

            let label = "\(lineNumber)" as NSString
            let size = label.size(withAttributes: attributes)
            let y = relativePoint.y + inset + fragment.minY + (fragment.height - size.height) / 2
            label.draw(at: NSPoint(x: ruleThickness - size.width - Design.Space.xs, y: y),
                       withAttributes: attributes)

            lineNumber += 1
            let next = NSMaxRange(lineRange)
            if next <= index { break }
            index = next
        }
    }
}
