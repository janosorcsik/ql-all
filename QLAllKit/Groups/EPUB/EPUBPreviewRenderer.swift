import AppKit
import Foundation

/// EPUB preview: a table of contents on the left, the chapter text on the right.
///
/// Both halves are native AppKit. The text is built by `XHTMLAttributedBuilder`
/// rather than a web view, which is what lets the same parsing serve the
/// thumbnail extension too and keeps the whole thing off WebKit.
@MainActor
public final class EPUBPreviewRenderer: PreviewRenderer {
    private let theme = Theme.reading

    public init() {}

    public func prepare(url: URL) async throws -> PreviewContent {
        // Mobipocket/AZW books (§9.9) live in this same appex — it's
        // conceptually "Books", not just "EPUB" — and reuse XHTMLAttributedBuilder,
        // but they're a completely different container format (Palm Database,
        // not zip) so they get their own document type and reader view.
        let ext = url.pathExtension.lowercased()
        if ["mobi", "azw", "azw3", "prc"].contains(ext) {
            let document = try await parseOffMain { try MOBIDocument(url: url) }
            let view = MOBIReaderView(document: document, theme: theme)
            return PreviewContent(view: view, preferredSize: PreviewContent.documentSize)
        }

        let document = try await parseOffMain { try EPUBDocument(url: url) }
        let view = EPUBReaderView(document: document, theme: theme)
        return PreviewContent(view: view, preferredSize: PreviewContent.documentSize)
    }
}

// MARK: - The reader

@MainActor
final class EPUBReaderView: ThemedBackgroundView {
    /// A chapter plus its children, rebuilt from the flat depth-tagged list the
    /// parser produces. `NSOutlineView` wants a tree and identity, so this is a
    /// class rather than a struct.
    final class Node {
        let chapter: EPUBDocument.Chapter
        var children: [Node] = []
        init(_ chapter: EPUBDocument.Chapter) { self.chapter = chapter }
    }

    private let document: EPUBDocument
    private let theme: Theme
    private let roots: [Node]
    private let outline = NSOutlineView()
    private let textView = CenteredColumnTextView()
    private let textScroll = NSScrollView()
    private let sidebarScroll = NSScrollView()
    private let split = NSSplitView()
    /// Height of the material bar the panes scroll under; every programmatic
    /// scroll has to land this far above the point it means.
    private var barHeight: CGFloat = 0
    private var didPlaceDivider = false
    private var renderedPath: String?
    /// Fragment identifier -> character offset, for the chapter on screen.
    private var anchors: [String: Int] = [:]

    init(document: EPUBDocument, theme: Theme) {
        self.document = document
        self.theme = theme
        self.roots = Self.tree(from: document.chapters)
        super.init(background: theme.background)

        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        split.translatesAutoresizingMaskIntoConstraints = false
        split.addArrangedSubview(makeSidebar())
        split.addArrangedSubview(makeTextPane())
        // The split view is born at zero size and only later stretched to the
        // panel. With equal holding priorities AppKit hands that growth to the
        // *first* arranged subview, so the sidebar swallowed the whole width
        // and the text pane sat at 0 pt: a preview that showed only the table
        // of contents. Pin the sidebar, let the text pane absorb the growth.
        split.setHoldingPriority(NSLayoutConstraint.Priority(rawValue: 260), forSubviewAt: 0)
        split.setHoldingPriority(NSLayoutConstraint.Priority(rawValue: 240), forSubviewAt: 1)

        let bar = MaterialBar(theme: theme)
        bar.addTitle(document.title)
        bar.addSummary(document.summary)
        bar.install(over: [sidebarScroll, textScroll], content: split, in: self)
        barHeight = bar.barHeight

        // reloadData first: expandItem is a no-op while the outline still
        // thinks it has zero rows, which is the state it is in until the data
        // source has been asked once.
        outline.reloadData()
        expandAll()
        showFirstChapter()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        // Place the divider once, the first time there is real width to divide.
        if !didPlaceDivider, split.bounds.width > 400 {
            didPlaceDivider = true
            PaneMemory.restore(split, key: "epub.contents", range: 160...360,
                               fallback: min(240, split.bounds.width * 0.3))
        }
    }

    // MARK: Construction

    private func makeSidebar() -> NSView {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("title"))
        column.width = 220
        column.resizingMask = .autoresizingMask
        outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.rowSizeStyle = .default
        // The sidebar idiom proper — rounded selection, inset rows — rather
        // than a data table's plain rows.
        outline.style = .sourceList
        // Chapter titles are sentences, not labels: "Chapter Twelve: In Which
        // the Author Digresses" was cut to "Chapter Twelve: In Whi…". Rows
        // grow to two lines; anything longer still has the full title as a
        // tooltip.
        outline.usesAutomaticRowHeights = true
        outline.indentationPerLevel = 14
        outline.backgroundColor = .clear
        outline.dataSource = self
        outline.delegate = self

        let scroll = sidebarScroll
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false

        // The table of contents is a structural region, and on this platform
        // those are set apart by a heavier material — Books and Finder both
        // do it — not by a different flat colour. Solid automatically when
        // the user has asked for reduced transparency.
        let sidebar = NSVisualEffectView()
        sidebar.material = .sidebar
        sidebar.blendingMode = .withinWindow
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        sidebar.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        sidebar.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: sidebar.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),
            sidebar.widthAnchor.constraint(greaterThanOrEqualToConstant: 160),
            sidebar.widthAnchor.constraint(lessThanOrEqualToConstant: 360)
        ])
        return sidebar
    }

    private func makeTextPane() -> NSView {
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = true
        textView.backgroundColor = theme.background.nsColor
        textView.textContainerInset = NSSize(width: 28, height: 24)
        textView.textContainer?.lineFragmentPadding = 0
        textView.isAutomaticLinkDetectionEnabled = false
        // The chapter's own links point inside the zip, which we cannot open,
        // and a preview that navigates away from what the user pressed space on
        // is worse than one that simply does not.
        textView.isAutomaticTextReplacementEnabled = false

        // Scrolling geometry. Without all four of these the text view stays the
        // size of its clip view, the layout manager never lays out past the
        // bottom edge, and the pane simply refuses to scroll.
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(
            width: 0,
            height: CGFloat.greatestFiniteMagnitude
        )

        textScroll.documentView = textView
        textScroll.hasVerticalScroller = true
        textScroll.hasHorizontalScroller = false
        textScroll.autohidesScrollers = true
        textScroll.drawsBackground = true
        textScroll.backgroundColor = theme.background.nsColor
        textScroll.translatesAutoresizingMaskIntoConstraints = false
        textScroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true
        return textScroll
    }

    // MARK: Content

    private func expandAll() {
        func walk(_ nodes: [Node]) {
            for node in nodes where !node.children.isEmpty {
                outline.expandItem(node, expandChildren: true)
                walk(node.children)
            }
        }
        walk(roots)
    }

    private func showFirstChapter() {
        // The first spine document is the reliable "beginning of the book" —
        // but it is very often the cover: an XHTML wrapper around one image
        // and no text at all, which renders as an empty pane and looks like
        // the preview failed. Walk forward to the first document with real
        // prose (title/copyright pages are short, so ask for a few hundred
        // characters), falling back to the first spine item if nothing has.
        guard let fallback = document.spine.first else { return }
        var probed: (path: String, rendered: XHTMLAttributedBuilder.Rendered)?
        let first = document.spine.prefix(8).first { path in
            guard let data = document.documents[path] else { return false }
            let rendered = XHTMLAttributedBuilder.build(data, theme: theme)
            probed = (path, rendered)
            let text = rendered.text.string.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.count >= 400
        } ?? fallback
        // The probe already built the chosen chapter; do not build it twice.
        show(path: first, fragment: nil, prebuilt: probed?.path == first ? probed?.rendered : nil)

        // Highlight the TOC entry pointing at that document, if there is one.
        var match: Node?
        func find(_ nodes: [Node]) {
            for node in nodes where match == nil {
                if node.chapter.path == first { match = node; return }
                find(node.children)
            }
        }
        find(roots)
        if let node = match ?? roots.first {
            let row = outline.row(forItem: node)
            if row >= 0 { outline.selectRowIndexes([row], byExtendingSelection: false) }
        }
    }

    private func show(path: String, fragment: String?,
                      prebuilt: XHTMLAttributedBuilder.Rendered? = nil) {
        if renderedPath != path {
            renderedPath = path

            let rendered: XHTMLAttributedBuilder.Rendered?
            if let prebuilt {
                rendered = prebuilt
            } else if let data = document.documents[path] {
                rendered = XHTMLAttributedBuilder.build(data, theme: theme)
            } else {
                rendered = nil
            }

            anchors = rendered?.anchors ?? [:]
            let text = rendered?.text ?? NSAttributedString(
                string: "This section has no text.",
                attributes: [
                    .font: Human.font(.body),
                    .foregroundColor: theme.secondary.nsColor
                ]
            )
            textView.textStorage?.setAttributedString(text)
        }

        // Even when the chapter was already on screen the fragment may differ:
        // many books put every section of a part into one XHTML file and point
        // the table of contents at anchors inside it.
        scroll(to: fragment.flatMap { anchors[$0] })
    }

    private func scroll(to offset: Int?) {
        guard let offset,
              offset > 0,
              let layoutManager = textView.layoutManager,
              let container = textView.textContainer
        else {
            textScroll.contentView.scroll(to: NSPoint(x: 0, y: -barHeight))
            textScroll.reflectScrolledClipView(textScroll.contentView)
            return
        }

        // The glyph range has to be laid out before it has a position — but only
        // up to the anchor. Laying out the whole container stalled on long
        // chapters, and TextKit lays the rest out lazily as the user scrolls.
        let clamped = min(offset, max(0, textView.string.utf16.count - 1))
        layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: clamped + 1))
        let glyphs = layoutManager.glyphRange(
            forCharacterRange: NSRange(location: clamped, length: 0),
            actualCharacterRange: nil
        )
        let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
        // Park the anchor at the top of the pane, not merely somewhere visible:
        // "jump to chapter" should put the heading under the user's eyes.
        let y = max(0, rect.minY + textView.textContainerInset.height - 8)
        textScroll.contentView.scroll(to: NSPoint(x: 0, y: y - barHeight))
        textScroll.reflectScrolledClipView(textScroll.contentView)
    }

    /// Rebuild the nesting from the flat, depth-tagged chapter list.
    private static func tree(from chapters: [EPUBDocument.Chapter]) -> [Node] {
        var roots: [Node] = []
        var path: [Node] = []
        for chapter in chapters {
            let node = Node(chapter)
            // Depths can jump by more than one in sloppy books, so clamp
            // instead of trusting the value.
            let depth = min(chapter.depth, path.count)
            path.removeSubrange(depth..<path.count)
            if let parent = path.last {
                parent.children.append(node)
            } else {
                roots.append(node)
            }
            path.append(node)
        }
        return roots
    }
}

// MARK: - Reading column

/// Caps the text column at ~700 pt and centres it by growing the horizontal
/// inset with the window. A line of prose that runs the full width of a large
/// Quick Look panel is unreadable; every book layout narrows the measure.
@MainActor
final class CenteredColumnTextView: NSTextView {
    private let maxColumnWidth: CGFloat = 700
    private let minimumHorizontalInset: CGFloat = 32

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let surplus = (newSize.width - maxColumnWidth) / 2
        let inset = max(minimumHorizontalInset, surplus)
        if abs(textContainerInset.width - inset) > 0.5 {
            textContainerInset = NSSize(width: inset, height: textContainerInset.height)
        }
    }
}

// MARK: - Outline data

extension EPUBReaderView: NSOutlineViewDataSource {
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? Node)?.children.count ?? roots.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? Node)?.children[index] ?? roots[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        !((item as? Node)?.children.isEmpty ?? true)
    }
}

extension EPUBReaderView: NSOutlineViewDelegate {
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? Node else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("chapter")
        let cell = outlineView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView
            ?? Self.makeCell(identifier: identifier)
        cell.textField?.stringValue = node.chapter.title
        cell.textField?.textColor = theme.foreground.nsColor
        // A wrapping label only wraps in its intrinsic size once it knows how
        // wide it may be; the column width minus this row's indentation.
        let indent = CGFloat(outlineView.level(forItem: item) + 1) * outlineView.indentationPerLevel
        cell.textField?.preferredMaxLayoutWidth = max(60, outlineView.bounds.width - indent - 24)
        cell.toolTip = node.chapter.title
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard let node = outline.item(atRow: outline.selectedRow) as? Node else { return }
        show(path: node.chapter.path, fragment: node.chapter.fragment)
    }

    private static func makeCell(identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = identifier
        let field = NSTextField(wrappingLabelWithString: "")
        field.font = Human.font(.body)
        field.maximumNumberOfLines = 2
        // Any truncating line-break mode silently turns the field single-line;
        // wrap, and let the *cell* truncate the second line instead.
        field.lineBreakMode = .byWordWrapping
        field.cell?.truncatesLastVisibleLine = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(field)
        cell.textField = field
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            field.topAnchor.constraint(equalTo: cell.topAnchor, constant: 4),
            field.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -4)
        ])
        return cell
    }
}

extension EPUBReaderView: NSSplitViewDelegate {
    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard didPlaceDivider, let sidebar = split.arrangedSubviews.first else { return }
        PaneMemory.remember(sidebar.bounds.width, for: "epub.contents")
        // Row heights depend on the width the titles may wrap into.
        outline.tableColumns.first?.width = max(60, outline.bounds.width)
        outline.noteHeightOfRows(withIndexesChanged: IndexSet(0..<outline.numberOfRows))
    }
}
