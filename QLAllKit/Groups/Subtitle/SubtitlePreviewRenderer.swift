import AppKit

/// A subtitle file as the table it is: cue number, time range, text. The raw
/// source would spend most of the window on `-->` arrows and blank lines.
@MainActor
public final class SubtitlePreviewRenderer: PreviewRenderer {
    public init() {}

    public func prepare(url: URL) async throws -> PreviewContent {
        let document = try await parseOffMain { try SubtitleDocument(url: url) }
        let view = SubtitleTableView(document: document, background: Theme.editor.background)
        return PreviewContent(view: view, preferredSize: PreviewContent.documentSize)
    }
}

@MainActor
final class SubtitleTableView: ThemedBackgroundView {
    private let document: SubtitleDocument
    private let table = NSTableView()
    private let digits = Human.digits(.body)
    private let body = Human.font(.body)

    init(document: SubtitleDocument, background: Theme.Color) {
        self.document = document
        super.init(background: background)

        table.applyListStyle(background: background)
        table.headerView = nil
        table.allowsMultipleSelection = true
        table.dataSource = self
        table.delegate = self
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        // Cue numbers, then `00:00:00,000 → 00:00:00,000`, then the text.
        for (name, width) in [("index", 48.0), ("time", 200.0), ("text", 440.0)] {
            let column = NSTableColumn(identifier: .init(name))
            column.width = width
            column.minWidth = name == "text" ? 160 : width
            table.addTableColumn(column)
        }

        MaterialBar.header(document.summary).install(over: table.embed(in: self, background: background), in: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The cue's text, with the italic, bold and underline the file asks for.
    private func textCell(_ entry: SubtitleDocument.Entry, in column: NSTableColumn) -> NSView {
        let prefix = entry.speaker.map { "\($0): " } ?? ""
        let field = table.listCell(column, prefix + entry.text, font: body)
        guard !entry.styles.isEmpty else { return field }

        // An attributed label takes its truncation from the string, not the cell.
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let text = NSMutableAttributedString(
            string: prefix + entry.text,
            attributes: [.font: body, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
        )
        let shift = prefix.utf16.count
        for style in entry.styles {
            let range = NSRange(location: shift + style.range.lowerBound, length: style.range.count)
            guard NSMaxRange(range) <= text.length else { continue }

            if style.traits.contains(.bold) || style.traits.contains(.italic) {
                // Semibold, not Bold: the one emphasis weight.
                var font = style.traits.contains(.bold)
                    ? NSFont.systemFont(ofSize: body.pointSize, weight: .semibold) : body
                if style.traits.contains(.italic) {
                    font = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(.italic),
                                  size: body.pointSize) ?? font
                }
                text.addAttribute(.font, value: font, range: range)
            }
            if style.traits.contains(.underline) {
                text.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            }
        }
        field.attributedStringValue = text
        return field
    }
}

extension SubtitleTableView: NSTableViewDataSource {
    func numberOfRows(in tableView: NSTableView) -> Int { document.entries.count }
}

extension SubtitleTableView: NSTableViewDelegate {
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn else { return nil }
        let entry = document.entries[row]

        switch tableColumn.identifier.rawValue {
        case "index":
            return table.listCell(tableColumn, Human.integer(entry.index), font: digits,
                                  color: .tertiaryLabelColor, alignment: .right)
        case "time":
            return table.listCell(tableColumn, entry.rangeText, font: digits, color: .secondaryLabelColor)
        default:
            return textCell(entry, in: tableColumn)
        }
    }
}
