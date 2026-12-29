import AppKit
import Foundation
import MermaidRender

/// No thumbnail: shrunk to an icon, a page of prose is a grey smear.
@MainActor
public final class MarkdownPreviewRenderer: PreviewRenderer {
    private let theme = Theme.editor

    public init() {}

    public func prepare(url: URL) async throws -> PreviewContent {
        // Diagram colours need the panel's appearance, readable only on the main actor.
        let diagrams = MarkdownAttributedBuilder.diagramTheme(for: theme)
        let content = try await buildOffMain { [theme] in
            try MarkdownReaderView.content(of: url, theme: theme, diagrams: diagrams)
        }
        let view = MarkdownReaderView(content: content, theme: theme)
        return PreviewContent(view: view, preferredSize: PreviewContent.documentSize)
    }
}

@MainActor
final class MarkdownReaderView: ThemedBackgroundView {

    struct Content {
        let text: NSAttributedString
        let summary: String
    }

    /// Runs off the main thread via `buildOffMain`.
    nonisolated static func content(of url: URL, theme: Theme, diagrams: DiagramTheme?) throws -> Content {
        let document = try MarkdownDocument(url: url)
        let text = NSMutableAttributedString()
        if let frontMatter = document.frontMatter {
            text.append(frontMatterBlock(frontMatter, theme: theme))
        }
        // The file's URL is the base for relative links like `[docs](docs/x.md)`.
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
    /// `false` lets AppKit open the link. Re-checks the builder's web/file-only
    /// rule so nothing else can leave the preview on a click.
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = link as? URL, let scheme = url.scheme?.lowercased() else { return true }
        return !(url.isFileURL || MarkdownAttributedBuilder.webSchemes.contains(scheme))
    }
}
