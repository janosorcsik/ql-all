import AppKit

/// Renders `.nfo` / `.diz` ASCII art for the Quick Look preview panel.
@MainActor
public final class NFOPreviewRenderer: PreviewRenderer {

    private let theme = Theme.asciiArt
    /// What a Quick Look panel will actually take.
    private static let smallest = CGSize(width: 480, height: 320)
    private static let largest = CGSize(width: 1400, height: 1000)

    public init() {}

    public func prepare(url: URL) async throws -> PreviewContent {
        let document = try await parseOffMain { try NFODocument(url: url) }

        let text = ReaderTextView(measure: .unwrapped, background: theme.background)
        text.scrollView.scrollerKnobStyle = .light
        text.smoothsFonts = false
        text.setText(MonospaceText.attributed(lines: document.lines, theme: theme))

        let view = ThemedBackgroundView(background: theme.background)
        let bar = MaterialBar(dark: true)
        bar.addSummary(Self.summary(for: document))
        if let sauce = document.sauce, let credit = Self.credit(for: sauce) { bar.addDetail(credit) }
        bar.install(over: text.scrollView, in: view)

        var size = Self.size(for: document, theme: theme)
        size.height = min(size.height + bar.barHeight, Self.largest.height)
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
            line = Human.fields([line, iso])
        }
        return line.isEmpty ? nil : line
    }

    /// Sizes the panel so the art fits without horizontal scrolling when possible.
    private static func size(for document: NFODocument, theme: Theme) -> CGSize {
        let font = theme.nsFont()
        let margins = Design.Margin.page * 2
        let width = CGFloat(max(document.columns, 40)) * font.maximumAdvancement.width + margins
        let height = CGFloat(document.lines.count) * Design.lineHeight(of: font) + margins

        return CGSize(width: min(max(width, smallest.width), largest.width),
                      height: min(max(height, smallest.height), largest.height))
    }
}
