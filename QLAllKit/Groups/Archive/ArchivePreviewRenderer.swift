//
//  ArchivePreviewRenderer.swift
//  QLAllKit
//
//  An archive listing as an outline view: the same shape Finder uses for a
//  folder, which is the mental model a user already has for "what is in here".
//

import AppKit
import QuickLookUI
import UniformTypeIdentifiers

@MainActor
public final class ArchivePreviewRenderer: PreviewRenderer {
    private let theme = Theme.editor

    public init() {}

    public func prepare(url: URL) async throws -> PreviewContent {
        let document = try ArchiveDocument(url: url)
        let view = ArchiveListingView(document: document, theme: theme)
        return PreviewContent(view: view, preferredSize: CGSize(width: 880, height: 600))
    }
}

/// Header line plus a four-column outline: name, size, permissions, date.
@MainActor
final class ArchiveListingView: NSView {
    private let document: ArchiveDocument
    private let theme: Theme
    private let outline = NSOutlineView()
    private let dateFormatter: DateFormatter

    init(document: ArchiveDocument, theme: Theme) {
        self.document = document
        self.theme = theme
        self.dateFormatter = {
            let formatter = DateFormatter()
            formatter.dateStyle = .short
            formatter.timeStyle = .short
            return formatter
        }()
        super.init(frame: .zero)

        wantsLayer = true
        layer?.backgroundColor = theme.background.cgColor

        let header = makeHeader()
        let scroll = makeOutline()
        addSubview(header)
        addSubview(scroll)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),

            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        outline.reloadData()
        expandTopLevel()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func makeHeader() -> NSView {
        let label = NSTextField(labelWithString: document.summary)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = theme.secondary.nsColor
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    private func makeOutline() -> NSScrollView {
        outline.translatesAutoresizingMaskIntoConstraints = false
        outline.style = .plain
        outline.rowHeight = 20
        outline.indentationPerLevel = 14
        outline.usesAlternatingRowBackgroundColors = true
        outline.gridStyleMask = []
        outline.headerView = NSTableHeaderView()
        outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outline.dataSource = self
        outline.delegate = self

        addColumn("name", title: "Name", width: 380, minimum: 160)
        addColumn("size", title: "Size", width: 90, alignment: .right)
        addColumn("mode", title: "Mode", width: 90)
        addColumn("date", title: "Modified", width: 150)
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

    /// Expands the roots, and keeps going while a directory is an only child.
    ///
    /// Nearly every release tarball is one folder deep before anything
    /// interesting appears; making the user click through `foo-1.2.3/` to see
    /// the contents is pure friction.
    private func expandTopLevel() {
        for root in document.roots {
            outline.expandItem(root)
            var node = root
            while node.isDirectory, node.children.count == 1,
                  let only = node.children.first, only.isDirectory {
                outline.expandItem(only)
                node = only
            }
        }
    }

    // NSFont lookups go through the font cache but still cost a dictionary
    // walk plus a descriptor match per call; these run once per visible cell
    // on every scroll tick, so resolve them once.
    private static let monoFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    private static let bodyFont = NSFont.systemFont(ofSize: 12)

    private func cell(_ text: String, monospaced: Bool, colour: NSColor,
                      alignment: NSTextAlignment = .left) -> NSView {
        let field = NSTextField(labelWithString: text)
        field.font = monospaced ? Self.monoFont : Self.bodyFont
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

    /// Name cell: a 16 pt icon in front of the label, the way Finder draws it.
    private func nameCell(_ text: String, colour: NSColor, icon: NSImage) -> NSView {
        let image = NSImageView(image: icon)
        image.translatesAutoresizingMaskIntoConstraints = false
        image.imageScaling = .scaleProportionallyUpOrDown

        let field = NSTextField(labelWithString: text)
        field.font = Self.bodyFont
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

    /// Folder / symlink / file → the real system icon, exactly the way Finder
    /// draws it. Earlier this used a tinted SF Symbol for folders and
    /// symlinks, but that came out invisible next to the text in practice
    /// (NSImageView + a palette-configured symbol image apparently doesn't
    /// reliably composite inside a reused NSTableCellView). NSWorkspace's
    /// own icon lookup needs no on-disk path for a bare UTType and always
    /// renders — same real folder/alias glyph the Finder uses, and it's
    /// visually consistent with the per-extension file icons below.
    private func icon(for node: ArchiveDocument.Node) -> NSImage {
        if node.isDirectory {
            return NSWorkspace.shared.icon(for: .folder)
        }
        if node.symlinkTarget != nil {
            return NSWorkspace.shared.icon(for: .symbolicLink)
        }
        let ext = (node.name as NSString).pathExtension
        let type = UTType(filenameExtension: ext.lowercased()) ?? .data
        return NSWorkspace.shared.icon(for: type)
    }
}

extension ArchiveListingView: NSOutlineViewDataSource {
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? ArchiveDocument.Node else { return document.roots.count }
        return node.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? ArchiveDocument.Node else { return document.roots[index] }
        return node.children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? ArchiveDocument.Node)?.children.isEmpty == false
    }
}

extension ArchiveListingView: NSOutlineViewDelegate {
    func outlineView(_ outlineView: NSOutlineView,
                     viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? ArchiveDocument.Node,
              let identifier = tableColumn?.identifier.rawValue else { return nil }

        switch identifier {
        case "name":
            var text = node.name
            if let target = node.symlinkTarget, !target.isEmpty { text += "  →  " + target }
            // Directories are told apart by their icon now, not by a colour —
            // a blue name next to a blue-tinted icon read as noisy/redundant.
            let colour = theme.foreground.nsColor
            return nameCell(text, colour: colour, icon: icon(for: node))

        case "size":
            // Directories show the rolled-up total, which is the number people
            // are looking for when they ask "how big is this folder".
            let value = node.isDirectory ? node.totalSize : node.size
            return cell(ArchiveDocument.bytes(value), monospaced: true,
                        colour: theme.secondary.nsColor, alignment: .right)

        case "mode":
            return cell(ArchiveDocument.permissions(node.mode), monospaced: true,
                        colour: theme.secondary.nsColor)

        case "date":
            let text = node.modified.map { dateFormatter.string(from: $0) } ?? ""
            return cell(text, monospaced: false, colour: theme.secondary.nsColor)

        default:
            return nil
        }
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { true }
}
