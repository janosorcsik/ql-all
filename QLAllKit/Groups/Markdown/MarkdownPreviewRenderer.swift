import AppKit
import Foundation
import MermaidRender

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
        // Diagram colours follow the panel's appearance, which only the main
        // actor can ask for. Everything else — reading, parsing, decoding
        // images, building the text — happens off it.
        let diagrams = MarkdownAttributedBuilder.diagramTheme(for: theme)
        let content = try await buildOffMain { [theme] in
            try MarkdownReaderView.content(of: url, theme: theme, diagrams: diagrams)
        }
        let view = MarkdownReaderView(content: content, theme: theme)
        return PreviewContent(view: view, preferredSize: PreviewContent.documentSize)
    }
}

// MARK: - Reader view

@MainActor
final class MarkdownReaderView: ThemedBackgroundView {

    /// What `content(of:theme:diagrams:)` prepares off the main thread.
    struct Content {
        let text: NSAttributedString
        let summary: String
    }

    /// Reads, parses and builds the whole document. Synchronous, and not
    /// main-actor isolated: the caller goes through `buildOffMain`.
    nonisolated static func content(of url: URL, theme: Theme, diagrams: DiagramTheme?) throws -> Content {
        let document = try MarkdownDocument(url: url)
        let text = NSMutableAttributedString()
        if let frontMatter = document.frontMatter {
            text.append(frontMatterBlock(frontMatter, theme: theme))
        }
        // The file's own URL is the base for relative links, so `[docs](docs/x.md)`
        // in a README resolves to the neighbouring file and can be clicked.
        text.append(MarkdownAttributedBuilder.build(document.parsed(), theme: theme,
                                                    baseURL: url, diagrams: diagrams))
        return Content(text: text, summary: document.summary)
    }

    init(content: Content, theme: Theme) {
        super.init(background: theme.background)

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        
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
        // Lay out what is looked at, not the whole document: without this
        // the layout manager works through all of it on the main thread
        // behind the first page, seconds at a time for a file of megabytes.
        layout.allowsNonContiguousLayout = true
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
        textView.delegate = self
        // Links open in the default browser on click. The colour and underline
        // are already baked into the runs by the builder, so this only stops
        // AppKit repainting them in its own blue.
        let linkAttributes: [NSAttributedString.Key: Any] = [
            .foregroundColor: theme.accent.nsColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
        textView.linkTextAttributes = linkAttributes

        // Into the (flipped) clip view before the text goes in: a text view
        // with no superview grows downwards from a fixed top, leaving its
        // origin far below zero, so "the top" would land on the last page.
        scroll.documentView = textView
        textView.textStorage?.setAttributedString(content.text)

        MaterialBar.header(content.summary, theme: theme).install(over: scroll, in: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Front matter as a dim monospaced preamble.
    ///
    /// Parsing the YAML would mean pulling in a YAML library to render six
    /// lines of `title:`/`date:`/`tags:` that read perfectly well as-is.
    private nonisolated static func frontMatterBlock(_ matter: String, theme: Theme) -> NSAttributedString {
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
            .backgroundColor: theme.foreground.withAlpha(0.05).nsColor,
            .qlBlockBackground: true,
            .paragraphStyle: paragraph,
        ])
    }
}

extension MarkdownReaderView: NSTextViewDelegate {
    /// `false` lets AppKit open the link. The builder only attaches links to
    /// the web and to documents beside this one; this is the same rule again
    /// at the last moment, so nothing else can leave the preview on a click.
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = link as? URL, let scheme = url.scheme?.lowercased() else { return true }
        return !(url.isFileURL || MarkdownAttributedBuilder.webSchemes.contains(scheme))
    }
}
