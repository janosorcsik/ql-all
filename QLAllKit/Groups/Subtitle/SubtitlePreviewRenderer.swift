import AppKit

/// Renders a subtitle file as a three-column table: cue number, time range,
/// text.
///
/// A subtitle file is a table, so it gets a table. Showing the raw SRT source
/// - the only thing the OS text previewer can do - wastes two thirds of the
/// window on `-->` arrows and blank separator lines. `NSTableView` is also
/// cheap here: it is view-based and only builds rows that are on screen, so a
/// 3000-cue file for a three hour film costs the same as a short one.
@MainActor
public final class SubtitlePreviewRenderer: PreviewRenderer {
    private let theme = Theme.editor

    public init() {}

    public func prepare(url: URL) async throws -> PreviewContent {
        let document = try await parseOffMain { try SubtitleDocument(url: url) }
        let view = SubtitleTableView(document: document, theme: theme)
        return PreviewContent(view: view, preferredSize: PreviewContent.documentSize)
    }
}

/// Header line plus the scrolling table.
@MainActor
final class SubtitleTableView: ThemedBackgroundView {
    private let document: SubtitleDocument
    private let theme: Theme
    private let table = NSTableView()

    init(document: SubtitleDocument, theme: Theme) {
        self.document = document
        self.theme = theme
        super.init(background: theme.background)

        MaterialBar.header(document.summary, theme: theme).install(over: makeTable(), in: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func makeTable() -> NSScrollView {
        table.dataSource = self
        table.delegate = self
        table.style = .plain
        table.rowSizeStyle = .custom
        table.usesAlternatingRowBackgroundColors = true
        table.gridStyleMask = []
        table.headerView = nil            // three self-evident columns
        table.backgroundColor = theme.background.nsColor
        table.selectionHighlightStyle = .regular
        table.allowsMultipleSelection = true
        table.intercellSpacing = NSSize(width: 12, height: 4)

        let number = NSTableColumn(identifier: .init("index"))
        number.width = 44
        number.minWidth = 36
        number.maxWidth = 60

        let time = NSTableColumn(identifier: .init("time"))
        // Wide enough for `00:00:00,000 → 00:00:00,000` at 11pt monospaced.
        time.width = 190
        time.minWidth = 150
        time.maxWidth = 240

        let text = NSTableColumn(identifier: .init("text"))
        text.width = 440
        text.minWidth = 160
        text.resizingMask = .autoresizingMask

        table.addTableColumn(number)
        table.addTableColumn(time)
        table.addTableColumn(text)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = theme.background.nsColor
        return scroll
    }

    private func cell(_ string: String, monospaced: Bool, color: NSColor, alignment: NSTextAlignment) -> NSTextField {
        let field = NSTextField(labelWithString: string)
        // Numbers and timecodes line up on monospaced digits without turning
        // the column into code.
        field.font = monospaced ? Human.digits(.body) : Human.font(.body)
        field.textColor = color
        field.alignment = alignment
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        return field
    }

    /// The cue's text, with the italic, bold and underline the file asks for.
    private func textCell(_ entry: SubtitleDocument.Entry) -> NSView {
        let prefix = entry.speaker.map { "\($0): " } ?? ""
        let color = theme.foreground.nsColor
        let field = cell(prefix + entry.text, monospaced: false, color: color, alignment: .left)
        guard !entry.styles.isEmpty else { return field }

        let base = Human.font(.body)
        // An attributed label takes its truncation from the string, not the cell.
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let body = NSMutableAttributedString(
            string: prefix + entry.text,
            attributes: [.font: base, .foregroundColor: color, .paragraphStyle: paragraph]
        )
        let shift = prefix.utf16.count
        for style in entry.styles {
            let range = NSRange(location: shift + style.range.lowerBound, length: style.range.count)
            guard NSMaxRange(range) <= body.length else { continue }

            var traits: NSFontDescriptor.SymbolicTraits = []
            if style.traits.contains(.italic) { traits.insert(.italic) }
            if style.traits.contains(.bold) { traits.insert(.bold) }
            if !traits.isEmpty {
                let descriptor = base.fontDescriptor.withSymbolicTraits(traits)
                body.addAttribute(.font, value: NSFont(descriptor: descriptor, size: base.pointSize) ?? base, range: range)
            }
            if style.traits.contains(.underline) {
                body.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            }
        }
        field.attributedStringValue = body
        return field
    }
}

extension SubtitleTableView: NSTableViewDataSource {
    func numberOfRows(in tableView: NSTableView) -> Int { document.entries.count }
}

extension SubtitleTableView: NSTableViewDelegate {
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, row < document.entries.count else { return nil }
        let entry = document.entries[row]

        switch tableColumn.identifier.rawValue {
        case "index":
            return cell("\(entry.index)", monospaced: true,
                        color: theme.secondary.nsColor, alignment: .right)
        case "time":
            return cell(entry.rangeText, monospaced: true,
                        color: theme.accent.nsColor, alignment: .left)
        default:
            return textCell(entry)
        }
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { 22 }
}
