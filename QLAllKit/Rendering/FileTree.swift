import AppKit
import UniformTypeIdentifiers

/// One row of a file listing. Directories carry `children`; files are leaves.
/// Shared by archives and torrents, so each fills only the fields it knows.
public final class FileNode: @unchecked Sendable {
    public let name: String
    public let isDirectory: Bool
    public let size: Int64
    public let modified: Date?
    public let mode: UInt16
    public let symlinkTarget: String?
    public let pieceCount: Int
    public fileprivate(set) var children: [FileNode] = []
    /// Bytes underneath this node, the node itself included.
    public fileprivate(set) var totalSize: Int64

    fileprivate init(name: String, isDirectory: Bool, entry: FileTree.Entry? = nil) {
        self.name = name
        self.isDirectory = isDirectory
        self.size = max(0, entry?.size ?? 0)
        self.modified = entry?.modified
        self.mode = entry?.mode ?? 0
        self.symlinkTarget = entry?.symlinkTarget
        self.pieceCount = entry?.pieceCount ?? 0
        self.totalSize = isDirectory ? 0 : size
    }
}

public enum FileTree {
    public struct Entry {
        let path: String
        let isDirectory: Bool
        let size: Int64
        let modified: Date?
        let mode: UInt16
        let symlinkTarget: String?
        let pieceCount: Int

        public init(path: String, isDirectory: Bool = false, size: Int64, modified: Date? = nil,
                    mode: UInt16 = 0, symlinkTarget: String? = nil, pieceCount: Int = 0) {
            self.path = path
            self.isDirectory = isDirectory
            self.size = size
            self.modified = modified
            self.mode = mode
            self.symlinkTarget = symlinkTarget
            self.pieceCount = pieceCount
        }
    }

    /// Turns a flat path list into a tree.
    ///
    /// Intermediate directories are synthesised: plenty of archives list
    /// `src/main.c` without ever listing `src/`. Stops before the tree would
    /// grow past `rowLimit` rows, synthesised folders included, and reports
    /// how many entries made it in.
    public static func build(_ entries: [Entry], rowLimit: Int) -> (roots: [FileNode], shown: Int) {
        let root = FileNode(name: "", isDirectory: true)
        var index: [String: FileNode] = ["": root]

        func split(_ path: String) -> (parent: String, name: String) {
            guard let slash = path.lastIndex(of: "/") else { return ("", path) }
            return (String(path[..<slash]), String(path[path.index(after: slash)...]))
        }

        func directory(at path: String) -> FileNode {
            if let existing = index[path] { return existing }
            let (parentPath, name) = split(path)
            let node = FileNode(name: name, isDirectory: true)
            directory(at: parentPath).children.append(node)
            index[path] = node
            return node
        }

        var rows = 0
        var shown = entries.count
        for (offset, entry) in entries.enumerated() {
            // Archives write `./foo` and trailing slashes inconsistently.
            var path = entry.path
            while path.hasPrefix("./") { path.removeFirst(2) }
            while path.hasSuffix("/") { path.removeLast() }
            guard !path.isEmpty, path != "." else { continue }

            let (parentPath, name) = split(path)
            let isDirectory = entry.isDirectory
            // Count the rows this entry would add before adding any.
            var missing = isDirectory ? 0 : 1
            var ancestor = Substring(isDirectory ? path : parentPath)
            while index[String(ancestor)] == nil {
                missing += 1
                ancestor = ancestor.lastIndex(of: "/").map { ancestor[..<$0] } ?? ""
            }
            guard rows + missing <= rowLimit else {
                shown = offset
                break
            }
            rows += missing

            if isDirectory {
                _ = directory(at: path)
            } else {
                directory(at: parentPath).children.append(FileNode(name: name, isDirectory: false, entry: entry))
            }
        }

        accumulate(root)
        sort(root)
        return (root.children, shown)
    }

    @discardableResult
    private static func accumulate(_ node: FileNode) -> Int64 {
        guard node.isDirectory else { return node.totalSize }
        var sum: Int64 = 0
        for child in node.children { sum = sum.saturatingAdd(accumulate(child)) }
        node.totalSize = sum
        return sum
    }

    /// Directories first, then by name the way Finder sorts.
    private static func sort(_ node: FileNode) {
        node.children.sort { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        for child in node.children where child.isDirectory { sort(child) }
    }
}

/// A Finder-style outline of a `FileTree`: name with the system icon, then
/// right-aligned numbers. The name column takes the spare width so the
/// numbers stay next to each other at the trailing edge.
@MainActor
public final class FileTreeView: ThemedBackgroundView {
    public struct Column {
        let title: String
        let width: CGFloat
        let numeric: Bool
        let monospaced: Bool
        let value: (FileNode) -> String

        /// `monospaced` for fixed-width codes (`rwxr-xr-x`) that should line up.
        public init(_ title: String, width: CGFloat, numeric: Bool = true, monospaced: Bool = false,
                    value: @escaping (FileNode) -> String) {
            self.title = title
            self.width = width
            self.numeric = numeric && !monospaced
            self.monospaced = monospaced
            self.value = value
        }
    }

    public let scrollView: NSScrollView
    private let outline = NSOutlineView()
    private let roots: [FileNode]
    private let columns: [Column]

    public init(roots: [FileNode], columns: [Column], background: Theme.Color) {
        self.roots = roots
        self.columns = columns
        self.scrollView = NSScrollView()
        super.init(background: background)

        outline.applyListStyle(background: background)
        outline.indentationPerLevel = Design.Space.m
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.dataSource = self
        outline.delegate = self

        let name = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        name.title = "Name"
        name.minWidth = 160
        name.resizingMask = .autoresizingMask
        outline.addTableColumn(name)
        outline.outlineTableColumn = name
        for (offset, spec) in columns.enumerated() {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("\(offset)"))
            column.title = spec.title
            column.width = spec.width
            column.minWidth = spec.width / 2
            column.headerCell.alignment = spec.numeric ? .right : .left
            outline.addTableColumn(column)
        }

        outline.embed(in: self, scroll: scrollView, background: background)

        outline.reloadData()
        expandTopLevel()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Expands the roots, and keeps going while a folder is an only child:
    /// nearly every release tarball is one folder deep before anything
    /// interesting appears.
    private func expandTopLevel() {
        for root in roots {
            var node = root
            outline.expandItem(node)
            while node.children.count == 1, let only = node.children.first, only.isDirectory {
                outline.expandItem(only)
                node = only
            }
        }
    }

    private static let nameFont = Human.font(.body)
    private static let numberFont = Human.digits(.body)
    private static let codeFont = Human.mono(.body)

    private func icon(for node: FileNode) -> NSImage {
        if node.isDirectory { return NSWorkspace.shared.icon(for: .folder) }
        if node.symlinkTarget != nil { return NSWorkspace.shared.icon(for: .symbolicLink) }
        let ext = (node.name as NSString).pathExtension.lowercased()
        return NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
    }

    private func reusableCell(_ identifier: NSUserInterfaceItemIdentifier, withIcon: Bool) -> NSTableCellView {
        if let cell = outline.makeView(withIdentifier: identifier, owner: nil) as? NSTableCellView {
            return cell
        }
        let cell = NSTableCellView()
        cell.identifier = identifier
        let field = NSTextField(labelWithString: "")
        field.lineBreakMode = .byTruncatingTail
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(field)
        cell.textField = field
        var constraints = [
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -Design.Space.xxs),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ]
        if withIcon {
            let image = NSImageView()
            image.translatesAutoresizingMaskIntoConstraints = false
            image.imageScaling = .scaleProportionallyUpOrDown
            cell.addSubview(image)
            cell.imageView = image
            constraints += [
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Design.Space.xxs),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: Design.Space.m),
                image.heightAnchor.constraint(equalToConstant: Design.Space.m),
                field.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: Design.Space.xs),
            ]
        } else {
            constraints.append(field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Design.Space.xxs))
        }
        NSLayoutConstraint.activate(constraints)
        return cell
    }
}

extension FileTreeView: NSOutlineViewDataSource {
    public func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? FileNode)?.children.count ?? roots.count
    }

    public func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? FileNode)?.children[index] ?? roots[index]
    }

    public func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? FileNode)?.children.isEmpty == false
    }
}

extension FileTreeView: NSOutlineViewDelegate {
    public func outlineView(_ outlineView: NSOutlineView,
                            viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? FileNode, let identifier = tableColumn?.identifier else { return nil }

        guard let index = Int(identifier.rawValue) else {
            let cell = reusableCell(identifier, withIcon: true)
            var text = node.name
            if let target = node.symlinkTarget, !target.isEmpty { text += "  →  " + target }
            cell.textField?.stringValue = text
            cell.textField?.font = Self.nameFont
            cell.imageView?.image = icon(for: node)
            return cell
        }

        let spec = columns[index]
        let cell = reusableCell(identifier, withIcon: false)
        cell.textField?.stringValue = spec.value(node)
        cell.textField?.font = spec.monospaced ? Self.codeFont : spec.numeric ? Self.numberFont : Self.nameFont
        cell.textField?.textColor = .secondaryLabelColor
        cell.textField?.alignment = spec.numeric ? .right : .left
        return cell
    }
}
