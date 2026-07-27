import AppKit

/// Renders `.nfo` / `.diz` ASCII art for the Quick Look preview panel.
@MainActor
public final class NFOPreviewRenderer: PreviewRenderer {

    private let theme = Theme.asciiArt

    public init() {}

    public func prepare(url: URL) async throws -> PreviewContent {
        let document = try NFODocument(url: url)

        var lines = document.lines
        if let sauce = document.sauce, let footer = Self.footer(for: sauce) {
            lines.append("")
            lines.append(footer)
        }

        let attributed = MonospaceText.attributed(lines: lines, theme: theme)
        // No wrapping: ASCII art has hard columns, and a wrapped line destroys it.
        let view = MonospaceTextView(attributedText: attributed, theme: theme, wraps: false)

        return PreviewContent(view: view, preferredSize: Self.size(for: document, theme: theme))
    }

    /// A one-line credit built from the SAUCE trailer.
    ///
    /// The Quick Look window title cannot be set from an extension, so any
    /// metadata worth showing has to live inside our own view.
    private static func footer(for sauce: SauceRecord) -> String? {
        var parts: [String] = []
        if !sauce.title.isEmpty { parts.append(sauce.title) }
        if !sauce.author.isEmpty { parts.append("by \(sauce.author)") }
        if !sauce.group.isEmpty { parts.append("[\(sauce.group)]") }
        if let date = sauce.date, date.count == 8 {
            let year = date.prefix(4)
            let month = date.dropFirst(4).prefix(2)
            let day = date.dropFirst(6).prefix(2)
            parts.append("\(year)-\(month)-\(day)")
        }
        guard !parts.isEmpty else { return nil }
        return "-- " + parts.joined(separator: " · ")
    }

    /// Sizes the panel so the art fits without horizontal scrolling when possible.
    private static func size(for document: NFODocument, theme: Theme) -> CGSize {
        let font = theme.nsFont()
        let advance = font.maximumAdvancement.width
        let lineHeight = (font.ascender - font.descender + font.leading).rounded(.up)
        let inset: CGFloat = 24  // textContainerInset on both sides

        let width = CGFloat(max(document.columns, 40)) * advance + inset + 16
        let height = CGFloat(document.lines.count + 2) * lineHeight + inset

        // Clamp to something a Quick Look panel will actually accept.
        return CGSize(width: min(max(width, 480), 1400),
                      height: min(max(height, 320), 1000))
    }
}
