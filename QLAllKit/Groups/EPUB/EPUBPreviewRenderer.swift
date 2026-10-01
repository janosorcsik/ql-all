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
    private let textView = CenteredColumnTextView(textKit1: ())
    private let textScroll = NSScrollView()
    private let sidebarScroll = NSScrollView()
    private let split = NSSplitView()
    /// Height of the material bar the panes scroll under; every programmatic
    /// scroll has to land this far above the point it means.
    private var barHeight: CGFloat = 0
    private var didPlaceDivider = false
    private var isRestoringDivider = false
    /// One chapter's stretch of the text storage. The reader appends the next
    /// chapter as the end of the text comes into view, so several can be loaded
    /// at once, in spine order.
    private struct Segment {
        let path: String
        /// Where the chapter's own text starts: after the cover on the first
        /// page, after the separator on the ones appended.
        let start: Int
        /// Fragment identifier -> character offset *within the chapter*.
        var anchors: [String: Int]
    }
    private var segments: [Segment] = []
    private var isAppending = false
    /// Past this many chapters loaded, the next one replaces them instead of
    /// being added: a book's images are decoded, and memory is not unlimited.
    private static let maxSegments = 10
    /// Appending starts when fewer than this many characters lie below the
    /// bottom edge of the view.
    private static let appendLookahead = 1500
    /// Every table-of-contents entry, grouped by the document it points into,
    /// for following the reading position through the outline.
    private let nodesByPath: [String: [Node]]
    /// The document the cover goes above (the first thing shown), if any.
    private var coverPath: String?
    private var textScale: CGFloat
    /// Set while the reader moves the view or the selection itself, so the
    /// scroll tracker and the selection handler do not answer their own echo.
    private var isNavigating = false
    private var isSyncingSelection = false
    private var flashToken = 0

    /// Steps of the text-size control; 1 is the book's normal size.
    private static let scaleSteps: [CGFloat] = [0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2]
    private static let scaleKey = "epub.textScale"

    init(document: EPUBDocument, theme: Theme) {
        self.document = document
        self.theme = theme
        let roots = Self.tree(from: document.chapters)
        self.roots = roots
        var byPath: [String: [Node]] = [:]
        func collect(_ nodes: [Node]) {
            for node in nodes {
                byPath[node.chapter.path, default: []].append(node)
                collect(node.children)
            }
        }
        collect(roots)
        self.nodesByPath = byPath
        let stored = CGFloat(UserDefaults.standard.double(forKey: Self.scaleKey))
        self.textScale = Self.scaleSteps.contains(stored) ? stored : 1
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
        bar.addAccessory(makeSizeControl())
        bar.install(over: [sidebarScroll, textScroll], content: split, in: self)
        barHeight = bar.barHeight

        textScroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(readingPositionChanged),
            name: NSView.boundsDidChangeNotification, object: textScroll.contentView)
        textView.onTextSize = { [weak self] step in self?.stepTextSize(step) }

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
            // Not inside this layout pass: the split lays itself out again
            // right after and put the sidebar back at its minimum width, and
            // the resize callback then saved that minimum as the user's choice.
            isRestoringDivider = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                PaneMemory.restore(self.split, key: "epub.contents", range: 160...360,
                                   fallback: min(240, self.split.bounds.width * 0.3))
                self.isRestoringDivider = false
                self.refreshSidebarLayout()
            }
        }
    }

    /// The outline's one column is as wide as the sidebar shows, no wider.
    /// Sizing it from the outline's own width never shrinks it: the outline
    /// is as wide as its columns, so a column that started too wide kept the
    /// titles laid out for a pane they were then clipped out of.
    private func fitOutlineColumn() {
        // `sizeLastColumnToFit` knows the table's own padding and the source
        // list's insets; computing them by hand is how this went wrong before.
        outline.sizeLastColumnToFit()
        if let column = outline.tableColumns.first, column.width < 60 { column.width = 60 }
    }

    /// After the sidebar changes width: refit the column, tell the rows already
    /// on screen how wide they may wrap, and re-measure their heights. Rows
    /// keep the wrap width they were created with, so without this a row built
    /// for a narrower pane stays tall after the pane grows, and vice versa.
    private func refreshSidebarLayout() {
        fitOutlineColumn()
        outline.enumerateAvailableRowViews { rowView, row in
            guard let cell = rowView.view(atColumn: 0) as? NSTableCellView,
                  let item = outline.item(atRow: row) else { return }
            cell.textField?.preferredMaxLayoutWidth = wrapWidth(for: item)
        }
        outline.noteHeightOfRows(withIndexesChanged: IndexSet(0..<outline.numberOfRows))
    }

    /// How wide a title may run in its row. The cell's own frame is the truth
    /// (the disclosure triangle, the indentation and the source list's insets
    /// all come out of it); the arithmetic is only for a row not laid out yet.
    fileprivate func wrapWidth(for item: Any) -> CGFloat {
        let row = outline.row(forItem: item)
        if row >= 0 {
            let cell = outline.frameOfCell(atColumn: 0, row: row).width
            if cell > 0 { return max(60, cell - 6) }
        }
        let indent = CGFloat(outline.level(forItem: item) + 1) * outline.indentationPerLevel
        return max(60, outline.bounds.width - indent - 29)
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
        textView.isAutomaticTextReplacementEnabled = false
        // Links that point inside the book move the reader; links to the web
        // are left inert (the builder gives them no target), because a preview
        // that navigates away from what the user pressed space on is worse
        // than one that simply does not.
        textView.delegate = self
        textView.linkTextAttributes = [
            .foregroundColor: theme.accent.nsColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand
        ]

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

    private func render(_ path: String) -> XHTMLAttributedBuilder.Rendered? {
        guard let data = document.documents[path] else { return nil }
        return XHTMLAttributedBuilder.build(
            data, theme: theme,
            context: .init(chapterPath: path, images: document.images, textScale: textScale))
    }

    private func showFirstChapter() {
        // The first spine document is the reliable "beginning of the book" —
        // but it is very often the cover: an XHTML wrapper around one image
        // and no text at all, which used to render as an empty pane and looked
        // like the preview failed. Walk forward to the first document with real
        // prose (title/copyright pages are short, so ask for a few hundred
        // characters), falling back to the first spine item if nothing has.
        guard let fallback = document.spine.first else { return }
        var probed: (path: String, rendered: XHTMLAttributedBuilder.Rendered)?
        let first = document.spine.prefix(8).first { path in
            guard let rendered = render(path) else { return false }
            probed = (path, rendered)
            let text = rendered.text.string.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.count >= 400
        } ?? fallback
        coverPath = first
        // The probe already built the chosen chapter; do not build it twice.
        show(path: first, fragment: nil, prebuilt: probed?.path == first ? probed?.rendered : nil)

        // Highlight the TOC entry pointing at that document, if there is one.
        if let node = nodesByPath[first]?.first ?? roots.first {
            select(node)
        }
    }

    /// The cover as a block above the first page, unless that page already
    /// opens with a picture (a cover wrapper document, say).
    private func coverPrefix(for text: NSAttributedString) -> NSAttributedString? {
        guard let data = document.coverImage else { return nil }
        var opensWithPicture = false
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: min(text.length, 64))) { value, _, stop in
            if value != nil { opensWithPicture = true; stop.pointee = true }
        }
        guard !opensWithPicture,
              let attachment = EPUBImages.coverAttachment(
                for: data, border: theme.secondary.withAlpha(0.35).nsColor)
        else { return nil }
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.paragraphSpacing = 28
        let run = NSMutableAttributedString(attachment: attachment)
        run.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: run.length))
        run.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: style]))
        return run
    }

    /// Shows a chapter: scrolls to it if it is already loaded (the first, or
    /// one appended on the way down), otherwise replaces the text with it.
    /// `localOffset` is a character offset inside the chapter, for putting the
    /// reader back at the same word after a rebuild.
    private func show(path: String, fragment: String?,
                      prebuilt: XHTMLAttributedBuilder.Rendered? = nil,
                      localOffset: Int? = nil) {
        // The place to scroll to as an offset into the whole text; `nil` is
        // the very top (with the cover, if there is one).
        var target: Int?

        if let index = segments.firstIndex(where: { $0.path == path }) {
            let segment = segments[index]
            if let local = localOffset ?? fragment.flatMap({ segment.anchors[$0] }) {
                target = segment.start + local
            } else if index > 0 {
                target = segment.start
            }
        } else {
            flashToken += 1
            let rendered = prebuilt ?? render(path)
            var text: NSAttributedString = rendered?.text ?? NSAttributedString(
                string: "This section has no text.",
                attributes: [
                    .font: Human.font(.body),
                    .foregroundColor: theme.secondary.nsColor
                ]
            )
            var start = 0
            if rendered != nil, path == coverPath, let prefix = coverPrefix(for: text) {
                let joined = NSMutableAttributedString(attributedString: prefix)
                joined.append(text)
                text = joined
                start = prefix.length
            }
            textView.textStorage?.setAttributedString(text)
            let segment = Segment(path: path, start: start, anchors: rendered?.anchors ?? [:])
            segments = [segment]
            // Even when the chapter was already on screen the fragment may
            // differ: many books put every section of a part into one XHTML
            // file and point the table of contents at anchors inside it.
            if let local = localOffset ?? fragment.flatMap({ segment.anchors[$0] }) {
                target = start + local
            }
        }

        beginNavigation()
        scroll(to: target)
        if localOffset == nil, let target, target > 0 { flash(at: target) }
        scheduleAppendCheck()
    }

    /// The scroll tracker ignores the moves the reader makes itself, which
    /// would otherwise re-select the outline row they started from.
    private func beginNavigation() {
        isNavigating = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            self?.isNavigating = false
        }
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

    /// Tints the paragraph a jump landed on for a moment, so the eye finds it.
    private func flash(at offset: Int) {
        guard let layoutManager = textView.layoutManager,
              let length = textView.textStorage?.length, offset < length else { return }
        var range = (textView.string as NSString).paragraphRange(for: NSRange(location: offset, length: 0))
        range.length = min(range.length, 400, length - range.location)
        guard range.length > 0 else { return }
        layoutManager.addTemporaryAttribute(
            .backgroundColor, value: theme.accent.withAlpha(0.22).nsColor, forCharacterRange: range)
        let token = flashToken
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1400))
            // A different chapter in the meantime has already dropped the tint.
            guard let self, token == self.flashToken,
                  let length = self.textView.textStorage?.length,
                  range.upperBound <= length else { return }
            self.textView.layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: range)
        }
    }

    // MARK: Outline following

    private func select(_ node: Node) {
        let row = outline.row(forItem: node)
        guard row >= 0, outline.selectedRow != row else { return }
        isSyncingSelection = true
        outline.selectRowIndexes([row], byExtendingSelection: false)
        outline.scrollRowToVisible(row)
        isSyncingSelection = false
    }

    /// The outline entry of `path` that the character `local` characters into
    /// that chapter falls under: the last one starting at or before it.
    private func syncOutline(path: String, local: Int) {
        guard let nodes = nodesByPath[path],
              let anchors = segments.first(where: { $0.path == path })?.anchors else { return }
        var best: Node?
        var bestOffset = -1
        for node in nodes {
            let start = node.chapter.fragment.flatMap { anchors[$0] } ?? 0
            if start <= local, start > bestOffset { best = node; bestOffset = start }
        }
        if let best { select(best) }
    }

    /// The character a little below the top edge of the visible text.
    private func characterIndex(atFraction fraction: CGFloat) -> Int {
        let visible = textScroll.documentVisibleRect
        let y = visible.minY + barHeight + (visible.height - barHeight) * fraction
        return textView.characterIndexForInsertion(at: NSPoint(x: textView.bounds.midX, y: y))
    }

    /// Which chapter a character belongs to, and how far into it. The cover
    /// and the separators count with the chapter after them.
    private func position(at index: Int) -> (segment: Int, local: Int)? {
        guard !segments.isEmpty else { return nil }
        let found = segments.lastIndex(where: { $0.start <= index }) ?? 0
        return (found, max(0, index - segments[found].start))
    }

    @objc private func readingPositionChanged() {
        appendWhileNearEnd()
        guard !isNavigating, let here = position(at: characterIndex(atFraction: 0.28)) else { return }
        syncOutline(path: segments[here.segment].path, local: here.local)
    }

    /// Follows a link inside the book.
    fileprivate func navigate(to target: (path: String, fragment: String?)) {
        guard document.documents[target.path] != nil else { return }
        show(path: target.path, fragment: target.fragment)
        let anchors = segments.first(where: { $0.path == target.path })?.anchors
        syncOutline(path: target.path, local: target.fragment.flatMap { anchors?[$0] } ?? 0)
    }

    // MARK: Reading on

    /// The next document in reading order after the last one loaded.
    private func nextPath() -> String? {
        guard let last = segments.last?.path,
              let index = document.spine.firstIndex(of: last) else { return nil }
        return document.spine[(index + 1)...].first { document.documents[$0] != nil }
    }

    /// A chapter that fits the view leaves nothing to scroll, so no scroll
    /// event would ever ask for the next one; ask once the text is in place.
    private func scheduleAppendCheck() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            self?.appendWhileNearEnd()
        }
    }

    /// Reading to the end of a chapter carries on into the next one: its text
    /// is added below, behind a small separator, as the end comes into view.
    private func appendWhileNearEnd() {
        guard !isAppending else { return }
        isAppending = true
        defer { isAppending = false }

        var added = 0
        while added < 4, let storage = textView.textStorage, let next = nextPath(),
              characterIndex(atFraction: 1) >= storage.length - Self.appendLookahead {
            if segments.count >= Self.maxSegments {
                // Start over from the next chapter rather than grow without bound.
                segments = []
                show(path: next, fragment: nil)
                if let node = nodesByPath[next]?.first { select(node) }
                return
            }
            guard let rendered = render(next) else { return }
            storage.beginEditing()
            storage.append(chapterSeparator())
            let start = storage.length
            storage.append(rendered.text)
            storage.endEditing()
            segments.append(Segment(path: next, start: start, anchors: rendered.anchors))
            added += 1
            // The next look at the bottom edge needs the new text laid out.
            textView.layoutManager?.ensureLayout(
                forCharacterRange: NSRange(location: start, length: min(rendered.text.length, 4000)))
        }
    }

    private func chapterSeparator() -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.paragraphSpacingBefore = 36
        style.paragraphSpacing = 36
        return NSAttributedString(string: "\u{2022}   \u{2022}   \u{2022}\n", attributes: [
            .font: Human.font(.body),
            .foregroundColor: theme.secondary.nsColor,
            .paragraphStyle: style
        ])
    }

    // MARK: Text size

    private func makeSizeControl() -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: ["A\u{2212}", "A+"], trackingMode: .momentary,
                                         target: self, action: #selector(sizeControlClicked(_:)))
        control.controlSize = .small
        control.setWidth(34, forSegment: 0)
        control.setWidth(34, forSegment: 1)
        control.toolTip = "Text size (\u{2318}\u{2212}  \u{2318}+  \u{2318}0)"
        return control
    }

    @objc private func sizeControlClicked(_ sender: NSSegmentedControl) {
        stepTextSize(sender.selectedSegment == 0 ? -1 : 1)
    }

    /// `-1` smaller, `1` larger, `0` back to the book's size.
    private func stepTextSize(_ step: Int) {
        let steps = Self.scaleSteps
        let current = steps.firstIndex(of: textScale) ?? steps.firstIndex(of: 1) ?? 0
        let next = step == 0 ? steps.firstIndex(of: 1)! : min(max(current + step, 0), steps.count - 1)
        guard steps[next] != textScale else { return }
        textScale = steps[next]
        UserDefaults.standard.set(Double(textScale), forKey: Self.scaleKey)

        // Rebuild what is on screen and put the reader back at the same word.
        let index = characterIndex(atFraction: 0.02)
        guard let here = position(at: index) else { return }
        let chapter = segments[here.segment]
        segments = []
        // On the cover (before the chapter's own text) stay at the very top.
        show(path: chapter.path, fragment: nil, localOffset: index >= chapter.start ? here.local : nil)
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

    /// ⌘+ / ⌘− / ⌘0, when the owner wants them: `1`, `-1`, `0`.
    var onTextSize: ((Int) -> Void)?

    /// TextKit 1 on purpose: `NSTextView()` opts into TextKit 2, which has no
    /// temporary attributes (the jump highlight) and falls back to TextKit 1
    /// on first use of `layoutManager` anyway, in the middle of a layout.
    convenience init(textKit1 _: Void) {
        let container = NSTextContainer()
        let layoutManager = NSLayoutManager()
        layoutManager.addTextContainer(container)
        let storage = NSTextStorage()
        storage.addLayoutManager(layoutManager)
        self.init(frame: .zero, textContainer: container)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let onTextSize,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              let key = event.charactersIgnoringModifiers else {
            return super.performKeyEquivalent(with: event)
        }
        switch key {
        case "+", "=": onTextSize(1)
        case "-": onTextSize(-1)
        case "0": onTextSize(0)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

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
        cell.textField?.preferredMaxLayoutWidth = wrapWidth(for: item)
        cell.toolTip = node.chapter.title
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isSyncingSelection,
              let node = outline.item(atRow: outline.selectedRow) as? Node else { return }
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
        guard didPlaceDivider, !isRestoringDivider, let sidebar = split.arrangedSubviews.first else { return }
        PaneMemory.remember(sidebar.bounds.width, for: "epub.contents")
        refreshSidebarLayout()
    }
}

extension EPUBReaderView: NSTextViewDelegate {
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        let url = (link as? URL) ?? (link as? String).flatMap { URL(string: $0) }
        guard let url, let target = EPUBLink.target(of: url) else { return false }
        navigate(to: target)
        return true
    }
}
