//
//  TorrentPreviewRenderer.swift
//  QLAllKit
//
//  A rich metadata header (name, size, info hash, magnet link, trackers,
//  piece size, dates, comment) above a Finder-style outline of the torrent's
//  file tree. Independent implementation from ArchivePreviewRenderer: this
//  type's outline datasource/delegate cast to TorrentDocument.Node, and the
//  header needs several more fields than a plain archive summary line.
//

import AppKit
import QuickLookUI
import UniformTypeIdentifiers

@MainActor
public final class TorrentPreviewRenderer: PreviewRenderer {
    private let theme = Theme.editor

    public init() {}

    public func prepare(url: URL) async throws -> PreviewContent {
        let document = try await parseOffMain { try TorrentDocument(url: url) }
        let view = TorrentListingView(document: document, theme: theme)
        return PreviewContent(view: view, preferredSize: PreviewContent.documentSize)
    }
}

@MainActor
final class TorrentListingView: ThemedBackgroundView {
    private let document: TorrentDocument
    private let theme: Theme
    private let outline = NSOutlineView()
    private let dateFormatter: DateFormatter

    init(document: TorrentDocument, theme: Theme) {
        self.document = document
        self.theme = theme
        self.dateFormatter = {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            return formatter
        }()
        super.init(background: theme.background)

        let scroll = makeOutline()

        let header = MaterialBar(theme: theme)
        header.addTitle(document.metadata.name)
        header.addSummary(document.summary)
        header.install(over: scroll, in: self)

        // The facts people copy — hash, magnet link — and the provenance
        // live in a footer, the way Finder keeps its status line: same
        // material as the header, the tree scrolls between the two.
        let footer = MaterialBar(theme: theme, edge: .bottom)
        footer.addDetail("Info hash: \(document.metadata.infoHash)", monospaced: true, selectable: true)
        footer.addDetail(document.magnetLink, monospaced: true, selectable: true,
                         truncation: .byTruncatingMiddle)
        let provenance = Human.fields([trackerSummary(), metadataSummary()])
        if !provenance.isEmpty { footer.addDetail(provenance) }
        if let comment = document.metadata.comment, !comment.isEmpty {
            footer.addDetail("\u{201c}\(comment)\u{201d}")
        }
        footer.install(over: scroll, in: self)

        outline.reloadData()
        for root in document.roots {
            outline.expandItem(root)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: - Header

    private func trackerSummary() -> String {
        let trackers = document.metadata.trackers
        guard !trackers.isEmpty else { return "" }
        if trackers.count == 1 {
            return "Tracker: \(trackers[0])"
        }
        return "\(Human.count(trackers.count, "tracker")): \(trackers[0]) and \(Human.count(trackers.count - 1, "more", plural: "more"))"
    }

    private func metadataSummary() -> String {
        let creator = document.metadata.createdBy.flatMap { $0.isEmpty ? nil : $0 }
        let date = document.metadata.creationDate.map { dateFormatter.string(from: $0) }
        switch (creator, date) {
        case let (creator?, date?): return "Created with \(creator) on \(date)"
        case let (creator?, nil): return "Created with \(creator)"
        case let (nil, date?): return "Created on \(date)"
        case (nil, nil): return ""
        }
    }

    // MARK: - Outline

    private func makeOutline() -> NSScrollView {
        outline.translatesAutoresizingMaskIntoConstraints = false
        outline.style = .plain
        outline.rowHeight = 22
        outline.indentationPerLevel = 14
        outline.usesAlternatingRowBackgroundColors = true
        outline.gridStyleMask = []
        outline.headerView = NSTableHeaderView()
        outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outline.dataSource = self
        outline.delegate = self

        addColumn("name", title: "Name", width: 480, minimum: 200)
        addColumn("size", title: "Size", width: 90, alignment: .right)
        addColumn("pieces", title: "Pieces", width: 80, alignment: .right)
        outline.outlineTableColumn = outline.tableColumns.first

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = theme.background.nsColor
        return scroll
    }

    private func addColumn(_ identifier: String, title: String, width: CGFloat,
                           minimum: CGFloat = 60, alignment: NSTextAlignment = .left) {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
        column.title = title
        column.width = width
        column.minWidth = minimum
        column.headerCell.alignment = alignment
        outline.addTableColumn(column)
    }

    private func cell(_ text: String, monospaced: Bool, colour: NSColor,
                      alignment: NSTextAlignment = .left) -> NSView {
        let field = NSTextField(labelWithString: text)
        field.font = monospaced ? Human.digits(.body) : Human.font(.body)
        field.textColor = colour
        field.alignment = alignment
        field.lineBreakMode = .byTruncatingTail
        field.translatesAutoresizingMaskIntoConstraints = false

        let container = NSTableCellView()
        container.addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 2),
            field.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -2),
            field.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])
        return container
    }

    private func nameCell(_ text: String, colour: NSColor, icon: NSImage) -> NSView {
        let image = NSImageView(image: icon)
        image.translatesAutoresizingMaskIntoConstraints = false
        image.imageScaling = .scaleProportionallyUpOrDown

        let field = NSTextField(labelWithString: text)
        field.font = Human.font(.body)
        field.textColor = colour
        field.lineBreakMode = .byTruncatingTail
        field.translatesAutoresizingMaskIntoConstraints = false

        let container = NSTableCellView()
        container.addSubview(image)
        container.addSubview(field)
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 2),
            image.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 16),
            image.heightAnchor.constraint(equalToConstant: 16),

            field.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 5),
            field.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -2),
            field.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])
        return container
    }

    /// Real system folder icon, same as ArchivePreviewRenderer — a tinted SF
    /// Symbol was invisible in practice inside a reused NSTableCellView.
    private func icon(for node: TorrentDocument.Node) -> NSImage {
        if node.isDirectory {
            return NSWorkspace.shared.icon(for: .folder)
        }
        let ext = (node.name as NSString).pathExtension
        let type = UTType(filenameExtension: ext.lowercased()) ?? .data
        return NSWorkspace.shared.icon(for: type)
    }
}

extension TorrentListingView: NSOutlineViewDataSource {
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? TorrentDocument.Node else { return document.roots.count }
        return node.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? TorrentDocument.Node else { return document.roots[index] }
        return node.children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? TorrentDocument.Node)?.children.isEmpty == false
    }
}

extension TorrentListingView: NSOutlineViewDelegate {
    func outlineView(_ outlineView: NSOutlineView,
                     viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? TorrentDocument.Node,
              let identifier = tableColumn?.identifier.rawValue else { return nil }

        switch identifier {
        case "name":
            // Directories are told apart by their icon now, not by a colour.
            return nameCell(node.name, colour: theme.foreground.nsColor, icon: icon(for: node))

        case "size":
            let value = node.isDirectory ? node.totalSize : node.size
            return cell(TorrentDocument.bytes(value), monospaced: true,
                        colour: theme.secondary.nsColor, alignment: .right)

        case "pieces":
            let text = node.isDirectory ? "" : "\(node.pieceCount)"
            return cell(text, monospaced: true, colour: theme.secondary.nsColor, alignment: .right)

        default:
            return nil
        }
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { true }
}
