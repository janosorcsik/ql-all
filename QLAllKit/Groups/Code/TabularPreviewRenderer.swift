import AppKit

/// A CSV or TSV file as a table, one column per field. Numbers align right
/// on monospaced digits so their places line up.
@MainActor
final class TabularTableView: ThemedBackgroundView {
    private let document: TabularDocument
    private let table = NSTableView()
    private let digits = Human.digits(.body)
    private let body = Human.font(.body)

    init(document: TabularDocument, theme: Theme) {
        self.document = document
        super.init(background: theme.background)

        table.applyListStyle(background: theme.background)
        table.gridStyleMask = [.solidVerticalGridLineMask]
        table.allowsMultipleSelection = true
        table.dataSource = self
        table.delegate = self
        // A header only when the file has one: placeholder names in a header
        // bar would read as data.
        table.headerView = document.hasHeader ? NSTableHeaderView() : nil

        for (index, name) in document.columns.enumerated() {
            let column = NSTableColumn(identifier: .init("\(index)"))
            column.title = name
            column.width = Self.width(for: index, name: name, document: document)
            column.minWidth = Design.Space.xxl
            column.resizingMask = .userResizingMask
            table.addTableColumn(column)
        }
        table.tableColumns.last?.resizingMask = [.userResizingMask, .autoresizingMask]

        let scroll = table.embed(in: self, background: theme.background, horizontal: true)
        MaterialBar.header(document.summary).install(over: scroll, in: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Roughly as wide as the longest of the first rows, so a yes/no column
    /// does not take the room of a description.
    private static func width(for index: Int, name: String, document: TabularDocument) -> CGFloat {
        var longest = name.count
        for row in document.rows.prefix(50) where index < row.cells.count {
            longest = max(longest, row.cells[index].count)
        }
        // About one 8pt advance per character, plus the cell's own margins;
        // never wider than half a reading column.
        return min(max(CGFloat(longest) * Design.Space.xs + Design.Space.l, Design.Space.xxl),
                   Design.readingWidth / 2)
    }
}

extension TabularTableView: NSTableViewDataSource {
    func numberOfRows(in tableView: NSTableView) -> Int { document.rows.count }
}

extension TabularTableView: NSTableViewDelegate {
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, row < document.rows.count,
              let index = Int(tableColumn.identifier.rawValue) else { return nil }
        let cells = document.rows[row].cells
        guard index < cells.count else { return nil }
        let text = cells[index]
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        // Double() also takes "nan", "inf" and hex; a number here is digits.
        let numeric = Double(trimmed)?.isFinite == true && trimmed.allSatisfy { "0123456789.,-+eE".contains($0) }
        return table.listCell(tableColumn, text, font: numeric ? digits : body, alignment: numeric ? .right : .left)
    }
}
