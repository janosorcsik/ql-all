import AppKit

/// Renders `.nfo` / `.diz` ASCII art for the Quick Look preview panel.
@MainActor
public final class NFOPreviewRenderer: PreviewRenderer {

    private let theme = Theme.asciiArt

    public init() {}

    public func prepare(url: URL) async throws -> PreviewContent {
        let document = try await parseOffMain { try NFODocument(url: url) }

        let attributed = MonospaceText.attributed(lines: document.lines, theme: theme)
        // No wrapping: ASCII art has hard columns, and a wrapped line destroys it.
        let scroll = MonospaceTextView(attributedText: attributed, theme: theme, wraps: false)

        // The same bar every other group has. The canvas is black in every
        // appearance — it is the artwork's own palette — so the bar is pinned
        // to the dark appearance too, rather than turning into a light strip
        // over black art when the Mac is in light mode.
        let view = ThemedBackgroundView(background: theme.background)
        let bar = MaterialBar(theme: theme)
        bar.appearance = NSAppearance(named: .darkAqua)
        bar.addSummary(Self.summary(for: document))
        if let sauce = document.sauce, let credit = Self.credit(for: sauce) { bar.addDetail(credit) }
        bar.install(over: scroll, in: view)

        var size = Self.size(for: document, theme: theme)
        size.height = min(size.height + bar.barHeight, 1000)
        return PreviewContent(view: view, preferredSize: size)
    }

    /// `NFO · 80 columns · 120 lines · CP437`
    private static func summary(for document: NFODocument) -> String {
        var parts = ["NFO", Human.count(document.columns, "column"), Human.count(document.lines.count, "line")]
        parts.append(Human.encodingName(document.encoding))
        return Human.fields(parts)
    }

    /// The credit from the SAUCE trailer: `Title by Author [Group] · 2003-05-12`.
    ///
    /// The Quick Look window title cannot be set from an extension, so any
    /// metadata worth showing has to live inside our own view.
    private static func credit(for sauce: SauceRecord) -> String? {
        var parts: [String] = []
        if !sauce.title.isEmpty { parts.append(sauce.title) }
        if !sauce.author.isEmpty { parts.append("by \(sauce.author)") }
        if !sauce.group.isEmpty { parts.append("[\(sauce.group)]") }
        var line = parts.joined(separator: " ")
        if let date = sauce.date, date.count == 8 {
            let iso = "\(date.prefix(4))-\(date.dropFirst(4).prefix(2))-\(date.dropFirst(6).prefix(2))"
            line = line.isEmpty ? iso : "\(line)  ·  \(iso)"
        }
        return line.isEmpty ? nil : line
    }

    /// Sizes the panel so the art fits without horizontal scrolling when possible.
    private static func size(for document: NFODocument, theme: Theme) -> CGSize {
        let font = theme.nsFont()
        let advance = font.maximumAdvancement.width
        let lineHeight = (font.ascender - font.descender + font.leading).rounded(.up)
        let inset: CGFloat = 24  // textContainerInset on both sides

        let width = CGFloat(max(document.columns, 40)) * advance + inset + 16
        let height = CGFloat(document.lines.count) * lineHeight + inset

        // Clamp to something a Quick Look panel will actually accept.
        return CGSize(width: min(max(width, 480), 1400),
                      height: min(max(height, 320), 1000))
    }
}
