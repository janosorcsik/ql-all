import AppKit
import Foundation
import MermaidRender

/// Renders Markdown as formatted prose instead of the system's raw text.
/// No thumbnail: shrunk to an icon, a page of prose is a grey smear.
@MainActor
public final class MarkdownPreviewRenderer: PreviewRenderer {
    private let theme = Theme.editor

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
        let text = ReaderTextView(measure: .column, background: theme.background)
        text.delegate = self
        text.setText(content.text)
        MaterialBar.header(content.summary).install(over: text.scrollView, in: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Front matter as a dim monospaced preamble; six lines of YAML read fine as-is.
    private nonisolated static func frontMatterBlock(_ matter: String, theme: Theme) -> NSAttributedString {
        let trimmed = matter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return NSAttributedString() }

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = Design.codeLeading
        paragraph.paragraphSpacing = Design.Space.l
        paragraph.firstLineHeadIndent = Design.Space.m
        paragraph.headIndent = Design.Space.m

        return NSAttributedString(string: trimmed + "\n", attributes: [
            .font: Design.mono(Design.TypeSize.ui),
            .foregroundColor: NSColor.secondaryLabelColor,
            .backgroundColor: Design.fill,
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
