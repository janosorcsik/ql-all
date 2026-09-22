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
            let document = try MOBIDocument(url: url)
            let view = MOBIReaderView(document: document, theme: theme)
            return PreviewContent(view: view, preferredSize: PreviewContent.documentSize)
        }

        let document = try EPUBDocument(url: url)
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
    private let split = NSSplitView()
    private var didPlaceDivider = false
    private var renderedPath: String?
    /// Fragment identifier -> character offset, for the chapter on screen.
    private var anchors: [String: Int] = [:]

    init(document: EPUBDocument, theme: Theme) {
        self.document = document
        self.theme = theme
        self.roots = Self.tree(from: document.chapters)
        super.init(background: theme.background)

        let header = makeHeader()
        split.isVertical = true
        split.dividerStyle = .thin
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

        addSubview(header)
        addSubview(split)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            split.topAnchor.constraint(equalTo: header.bottomAnchor),
            split.leadingAnchor.constraint(equalTo: leadingAnchor),
            split.trailingAnchor.constraint(equalTo: trailingAnchor),
            split.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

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
            split.setPosition(min(240, split.bounds.width * 0.3), ofDividerAt: 0)
        }
    }

    // MARK: Construction

    private func makeHeader() -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: document.title)
        title.font = Human.font(.title3, weight: .semibold)
        title.textColor = theme.foreground.nsColor
        title.lineBreakMode = .byTruncatingTail
        title.translatesAutoresizingMaskIntoConstraints = false

        let subtitle = NSTextField(labelWithString: document.summary)
        subtitle.font = Human.font(.subheadline)
        subtitle.textColor = theme.secondary.nsColor
        subtitle.lineBreakMode = .byTruncatingTail
        subtitle.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(title)
        container.addSubview(subtitle)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            title.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            title.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -16),
            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
            subtitle.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            subtitle.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -16),
            subtitle.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10)
        ])
        return container
    }

    private func makeSidebar() -> NSView {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("title"))
        column.width = 220
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.rowSizeStyle = .small
        outline.style = .inset
        outline.usesAutomaticRowHeights = false
        outline.rowHeight = 22
        outline.indentationPerLevel = 14
        outline.backgroundColor = .clear
        outline.dataSource = self
        outline.delegate = self

        let scroll = NSScrollView()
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
        textView.textContainerInset = NSSize(width: 32, height: 24)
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
        let first = document.spine.prefix(8).first { path in
            guard let data = document.documents[path] else { return false }
            let rendered = XHTMLAttributedBuilder.build(data, theme: theme)
            let text = rendered.text.string.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.count >= 400
        } ?? fallback
        show(path: first, fragment: nil)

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

    private func show(path: String, fragment: String?) {
        if renderedPath != path {
            renderedPath = path

            let rendered: XHTMLAttributedBuilder.Rendered?
            if let data = document.documents[path] {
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
            textScroll.contentView.scroll(to: .zero)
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
        textScroll.contentView.scroll(to: NSPoint(x: 0, y: y))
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
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard let node = outline.item(atRow: outline.selectedRow) as? Node else { return }
        show(path: node.chapter.path, fragment: node.chapter.fragment)
    }

    private static func makeCell(identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = identifier
        let field = NSTextField(labelWithString: "")
        field.font = Human.font(.body)
        field.lineBreakMode = .byTruncatingTail
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(field)
        cell.textField = field
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }
}
