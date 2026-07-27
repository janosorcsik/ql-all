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
        let document = try SubtitleDocument(url: url)
        let view = SubtitleTableView(document: document, theme: theme)
        return PreviewContent(view: view, preferredSize: CGSize(width: 720, height: 560))
    }
}

/// Header line plus the scrolling table.
@MainActor
final class SubtitleTableView: NSView {
    private let document: SubtitleDocument
    private let theme: Theme
    private let table = NSTableView()

    init(document: SubtitleDocument, theme: Theme) {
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

    private func cell(_ string: String, monospaced: Bool, color: NSColor, alignment: NSTextAlignment) -> NSView {
        let field = NSTextField(labelWithString: string)
        field.font = monospaced
            ? .monospacedSystemFont(ofSize: 11, weight: .regular)
            : .systemFont(ofSize: 12)
        field.textColor = color
        field.alignment = alignment
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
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
            let body = entry.speaker.map { "\($0): \(entry.text)" } ?? entry.text
            return cell(body, monospaced: false,
                        color: theme.foreground.nsColor, alignment: .left)
        }
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { 22 }
}
