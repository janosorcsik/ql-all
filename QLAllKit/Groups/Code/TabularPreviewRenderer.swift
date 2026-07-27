//
//  TabularPreviewRenderer.swift
//  QLAllKit
//
//  Renders a `TabularDocument` as a table with one column per field.
//
//  Reuses the layout shape of `SubtitlePreviewRenderer` (summary line above a
//  view-based `NSTableView`) for the same reason it works there: a table only
//  builds the rows currently on screen, so a 50,000-row CSV costs the same as
//  a ten-row one.
//

import AppKit

/// Header line plus the scrolling table. Instantiated directly by
/// `CodePreviewRenderer` — CSV/TSV routing lives there, not in its own
/// extension.
@MainActor
final class TabularTableView: NSView {
    private let document: TabularDocument
    private let theme: Theme
    private let table = NSTableView()

    init(document: TabularDocument, theme: Theme) {
        self.document = document
        self.theme = theme
        super.init(frame: .zero)

        wantsLayer = true
        layer?.backgroundColor = theme.background.cgColor

        let header = NSTextField(labelWithString: document.summary)
        header.font = .systemFont(ofSize: 11, weight: .medium)
        header.textColor = theme.secondary.nsColor
        header.translatesAutoresizingMaskIntoConstraints = false

        let scroll = makeTable()
        scroll.translatesAutoresizingMaskIntoConstraints = false

        addSubview(header)
        addSubview(scroll)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            header.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),

            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func makeTable() -> NSScrollView {
        table.dataSource = self
        table.delegate = self
        table.style = .plain
        table.rowSizeStyle = .custom
        table.usesAlternatingRowBackgroundColors = true
        table.gridStyleMask = [.solidVerticalGridLineMask]
        table.backgroundColor = theme.background.nsColor
        table.selectionHighlightStyle = .regular
        table.allowsMultipleSelection = true
        table.intercellSpacing = NSSize(width: 10, height: 3)

        // A real header row only when the file actually has one — showing
        // the "1, 2, 3…" placeholders in a header bar would look like data
        // the reader is supposed to trust.
        table.headerView = document.hasHeader ? NSTableHeaderView() : nil

        for (index, name) in document.columns.enumerated() {
            let column = NSTableColumn(identifier: .init("col-\(index)"))
            column.title = name
            column.width = Self.width(for: index, name: name, document: document)
            column.minWidth = 60
            column.resizingMask = .userResizingMask
            table.addTableColumn(column)
        }
        if let last = table.tableColumns.last {
            last.resizingMask = [.userResizingMask, .autoresizingMask]
        }

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = theme.background.nsColor
        return scroll
    }

    /// A rough content-driven width so a short "yes/no" column does not eat
    /// the same real estate as a free-text description column.
    private static func width(for index: Int, name: String, document: TabularDocument) -> CGFloat {
        let sampleCount = min(document.rows.count, 50)
        var longest = name.count
        for row in document.rows.prefix(sampleCount) where index < row.cells.count {
            longest = max(longest, row.cells[index].count)
        }
        let width = CGFloat(longest) * 7 + 24
        return min(max(width, 70), 320)
    }

    private func cell(_ text: String, alignment: NSTextAlignment) -> NSView {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 12)
        field.textColor = theme.foreground.nsColor
        field.alignment = alignment
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        return field
    }
}

extension TabularTableView: NSTableViewDataSource {
    func numberOfRows(in tableView: NSTableView) -> Int { document.rows.count }
}

extension TabularTableView: NSTableViewDelegate {
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, row < document.rows.count else { return nil }
        let raw = tableColumn.identifier.rawValue
        guard raw.hasPrefix("col-"), let index = Int(raw.dropFirst(4)) else { return nil }

        let cells = document.rows[row].cells
        guard index < cells.count else { return nil }
        let text = cells[index]
        let looksNumeric = !text.isEmpty
            && Double(text.trimmingCharacters(in: .whitespaces)) != nil
        return cell(text, alignment: looksNumeric ? .right : .left)
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { 22 }
}
