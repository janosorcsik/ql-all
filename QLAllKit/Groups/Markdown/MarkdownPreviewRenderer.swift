import AppKit
import Foundation

/// Renders Markdown as formatted prose in a plain `NSTextView`.
///
/// The user asked for rendering, not source: "forráskód csak kódnál jelenjen
/// meg, a többinél rendering kell". What the system already does for a `.md`
/// file is dump the raw text, so headings, tables and code fences all arrive as
/// unstyled characters. This replaces that with the real thing.
///
/// There is deliberately no thumbnail counterpart. Shrunk to an icon, a page of
/// prose is a grey smear.
@MainActor
public final class MarkdownPreviewRenderer: PreviewRenderer {
    private let theme = Theme.reading

    public init() {}

    public func prepare(url: URL) async throws -> PreviewContent {
        let document = try MarkdownDocument(url: url)
        // The file's own URL is the base for relative links, so `[docs](docs/x.md)`
        // in a README resolves to the neighbouring file and can be clicked.
        let view = MarkdownReaderView(document: document, theme: theme, baseURL: url)
        return PreviewContent(view: view, preferredSize: CGSize(width: 820, height: 620))
    }
}

// MARK: - Reader view

@MainActor
final class MarkdownReaderView: NSView {
    private let theme: Theme

    init(document: MarkdownDocument, theme: Theme, baseURL: URL?) {
        self.theme = theme
        super.init(frame: .zero)

        wantsLayer = true
        layer?.backgroundColor = theme.background.cgColor

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.scrollerKnobStyle = .light

        // Built around an explicit TextKit 1 stack rather than `NSTextView()`,
        // which would opt into TextKit 2 and never consult the layout manager.
        // `BlockBackgroundLayoutManager` is what turns the fenced-code tint into
        // a full-width band instead of a stack of glyph-tight stripes.
        let storage = NSTextStorage()
        let layout = BlockBackgroundLayoutManager()
        let unbounded = CGSize(width: CGFloat(0), height: CGFloat.greatestFiniteMagnitude)
        let container = NSTextContainer(size: unbounded)
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)

        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 820, height: 620),
                                  textContainer: container)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 28, height: 24)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        // The `NSTextView()` initialiser sets these up; the container-based one
        // leaves `maxSize` at the initial frame, which pins the view to 620 pt
        // and hides everything below the fold.
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                  height: CGFloat.greatestFiniteMagnitude)
        textView.displaysLinkToolTips = true
        // Links open in the default browser on click. The colour and underline
        // are already baked into the runs by the builder, so this only stops
        // AppKit repainting them in its own blue.
        let linkAttributes: [NSAttributedString.Key: Any] = [
            .foregroundColor: theme.accent.nsColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
        textView.linkTextAttributes = linkAttributes

        var body = NSAttributedString()
        if let frontMatter = document.frontMatter {
            body = Self.frontMatterBlock(frontMatter, theme: theme)
        }
        let rendered = MarkdownAttributedBuilder.build(document.parsed(),
                                                       theme: theme,
                                                       baseURL: baseURL)
        let combined = NSMutableAttributedString(attributedString: body)
        combined.append(rendered)
        textView.textStorage?.setAttributedString(combined)

        scroll.documentView = textView
        addSubview(scroll)

        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Front matter as a dim monospaced preamble.
    ///
    /// Parsing the YAML would mean pulling in a YAML library to render six
    /// lines of `title:`/`date:`/`tags:` that read perfectly well as-is.
    private static func frontMatterBlock(_ matter: String, theme: Theme) -> NSAttributedString {
        let trimmed = matter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return NSAttributedString() }

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = 1.2
        paragraph.paragraphSpacing = 18
        paragraph.firstLineHeadIndent = 10
        paragraph.headIndent = 10

        return NSAttributedString(string: trimmed + "\n", attributes: [
            .font: NSFont(name: theme.monospaceName, size: 11)
                ?? .monospacedSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: theme.secondary.nsColor,
            .backgroundColor: theme.foreground.nsColor.withAlphaComponent(0.05),
            .qlBlockBackground: true,
            .paragraphStyle: paragraph,
        ])
    }
}
