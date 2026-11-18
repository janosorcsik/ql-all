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
            let content = try await buildOffMain { [theme] in
                MOBIReaderView.content(of: document, theme: theme)
            }
            let view = MOBIReaderView(document: document, theme: theme, content: content)
            return PreviewContent(view: view, preferredSize: PreviewContent.documentSize)
        }

        let document = try await parseOffMain { try EPUBDocument(url: url) }
        // The first page is built before there is a view to show it in, so
        // the panel never waits on the main thread for a chapter.
        let textScale = EPUBReaderView.storedTextScale
        let opening = try await buildOffMain { [theme] in
            EPUBReaderView.opening(of: document, theme: theme, textScale: textScale)
        }
        let view = EPUBReaderView(document: document, theme: theme, textScale: textScale, opening: opening)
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
    /// Spine index of the last document read into the view. Reading on
    /// continues after it; an index rather than a path, because a spine may
    /// name the same document twice.
    private var loadedThrough: Int?
    /// Counts the requests to show a chapter. A chapter is built off the
    /// main thread, and one that arrives after a newer request is dropped.
    private var showToken = 0
    /// True from a chapter being asked for until it is on screen. The text
    /// still showing is the old one, and its reading position must not pull
    /// the outline's selection back to where it was.
    private var isLoadingChapter = false
    /// The cover, decoded once, for the top of the first page.
    private let cover: NSTextAttachment?
    /// Past this many chapters loaded, the next one replaces them instead of
    /// being added: a book's images are decoded, and memory is not unlimited.
    private static let maxSegments = 10
    /// Appending starts when fewer than this many characters lie below the
    /// bottom edge of the view.
    private static let appendLookahead = 1500
    /// Longest stretch laid out in one go to place a jump exactly: a quarter
    /// of a second, and more than a chapter of any ordinary book.
    private static let exactLayoutLength = 500_000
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

    private let noteCard = EPUBNoteCard()
    /// The note on the card, as the link that opened it names it.
    private var shownNote: (path: String, fragment: String)?
    /// Counts the notes asked for; one built off the main thread that
    /// arrives after a newer request, or after the card was closed, is dropped.
    private var noteToken = 0
    /// Where the pane was scrolled to when the card came up. The card goes
    /// with its sentence: scroll on, and it is gone.
    private var noteScrollOrigin: CGFloat = 0
    /// The last document a note was read from. A book keeps its notes in one
    /// place, so the next reference very likely wants the same one.
    private var noteSource: (path: String, scale: CGFloat, rendered: XHTMLAttributedBuilder.Rendered)?
    private static let noteScrollTolerance: CGFloat = 40

    /// Steps of the text-size control; 1 is the book's normal size.
    private static let scaleSteps: [CGFloat] = [0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2]
    private static let scaleKey = "epub.textScale"

    /// What `opening(of:theme:textScale:)` prepares off the main thread: the
    /// document the book opens on, already built, and the decoded cover.
    struct Opening {
        let path: String?
        let rendered: XHTMLAttributedBuilder.Rendered?
        let cover: NSTextAttachment?
    }

    /// The text size the reader last used.
    static var storedTextScale: CGFloat {
        let stored = CGFloat(UserDefaults.standard.double(forKey: scaleKey))
        return scaleSteps.contains(stored) ? stored : 1
    }

    init(document: EPUBDocument, theme: Theme, textScale: CGFloat, opening: Opening) {
        self.document = document
        self.theme = theme
        self.cover = opening.cover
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
        self.textScale = textScale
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
        bar.addSummary(document.summary)
        bar.addAccessory(makeSizeControl())
        bar.install(over: [sidebarScroll, textScroll], content: split, in: self)
        barHeight = bar.barHeight
        installNoteCard()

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
        showFirstChapter(opening)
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

    /// Builds one chapter. Synchronous, and not main-actor isolated: callers
    /// go through `buildOffMain`.
    private nonisolated static func render(_ path: String, of document: EPUBDocument, theme: Theme,
                                           textScale: CGFloat) -> XHTMLAttributedBuilder.Rendered? {
        guard let data = document.documents[path] else { return nil }
        return XHTMLAttributedBuilder.build(
            data, theme: theme,
            context: .init(chapterPath: path, images: document.images, textScale: textScale))
    }

    /// Chooses the document the book opens on, and builds it.
    nonisolated static func opening(of document: EPUBDocument, theme: Theme, textScale: CGFloat) -> Opening {
        // The first spine document is the reliable "beginning of the book" —
        // but it is very often the cover: an XHTML wrapper around one image
        // and no text at all, which used to render as an empty pane and looked
        // like the preview failed. Walk forward to the first document with real
        // prose (title/copyright pages are short, so ask for a few hundred
        // characters), falling back to the first spine item if nothing has.
        var probed: (path: String, rendered: XHTMLAttributedBuilder.Rendered)?
        var fallback: XHTMLAttributedBuilder.Rendered?
        let first = document.spine.prefix(8).enumerated().first { index, path in
            guard !Task.isCancelled,
                  let rendered = render(path, of: document, theme: theme, textScale: textScale) else { return false }
            probed = (path, rendered)
            // Kept, so a book with no prose at all does not build it twice.
            if index == 0 { fallback = rendered }
            let text = rendered.text.string.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.count >= 400
        }?.element ?? document.spine.first
        let cover = document.coverImage.flatMap {
            EPUBImages.coverAttachment(for: $0, border: theme.secondary.withAlpha(0.35).nsColor)
        }
        return Opening(path: first, rendered: probed?.path == first ? probed?.rendered : fallback, cover: cover)
    }

    private func showFirstChapter(_ opening: Opening) {
        guard let first = opening.path else { return }
        coverPath = first
        display(path: first, rendered: opening.rendered, fragment: nil, localOffset: nil, spineIndex: nil)

        // Highlight the TOC entry pointing at that document, if there is one.
        if let node = nodesByPath[first]?.first ?? roots.first {
            select(node)
        }
    }

    /// The cover as a block above the first page, unless that page already
    /// opens with a picture (a cover wrapper document, say).
    private func coverPrefix(for text: NSAttributedString) -> NSAttributedString? {
        guard let attachment = cover else { return nil }
        var opensWithPicture = false
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: min(text.length, 64))) { value, _, stop in
            if value != nil { opensWithPicture = true; stop.pointee = true }
        }
        guard !opensWithPicture else { return nil }
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.paragraphSpacing = 28
        let run = NSMutableAttributedString(attachment: attachment)
        run.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: run.length))
        run.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: style]))
        return run
    }

    /// Shows a chapter: scrolls to it if it is already loaded (the first, or
    /// one appended on the way down), otherwise builds it off the main thread
    /// and replaces the text with it when it is ready.
    /// `localOffset` is a character offset inside the chapter, for putting the
    /// reader back at the same word after a rebuild. `spineIndex` says which
    /// occurrence of `path` this is, when the caller knows. `completion` runs
    /// once the chapter is on screen.
    private func show(path: String, fragment: String?,
                      localOffset: Int? = nil, spineIndex: Int? = nil,
                      then completion: (() -> Void)? = nil) {
        showToken += 1
        dismissNote()
        if let index = segments.firstIndex(where: { $0.path == path }) {
            isLoadingChapter = false
            // The place to scroll to as an offset into the whole text; `nil`
            // is the very top (with the cover, if there is one).
            var target: Int?
            let segment = segments[index]
            if let local = localOffset ?? fragment.flatMap({ segment.anchors[$0] }) {
                target = segment.start + local
            } else if index > 0 {
                target = segment.start
            }
            reveal(target, flashes: localOffset == nil)
            completion?()
            return
        }

        let token = showToken
        isLoadingChapter = true
        let (document, theme, textScale) = (self.document, self.theme, self.textScale)
        Task { [weak self] in
            let rendered = try? await buildOffMain {
                Self.render(path, of: document, theme: theme, textScale: textScale)
            }
            guard let self, token == self.showToken else { return }
            self.display(path: path, rendered: rendered, fragment: fragment,
                         localOffset: localOffset, spineIndex: spineIndex)
            completion?()
        }
    }

    /// Replaces the text with one chapter and moves to the place asked for.
    private func display(path: String, rendered: XHTMLAttributedBuilder.Rendered?,
                         fragment: String?, localOffset: Int?, spineIndex: Int?) {
        flashToken += 1
        var text: NSAttributedString = rendered?.text ?? NSAttributedString()
        var start = 0
        if rendered != nil, path == coverPath, let prefix = coverPrefix(for: text) {
            let joined = NSMutableAttributedString(attributedString: prefix)
            joined.append(text)
            text = joined
            start = prefix.length
        }
        if text.length == 0 {
            text = NSAttributedString(
                string: "This section has no text.",
                attributes: [
                    .font: Human.font(.body),
                    .foregroundColor: theme.secondary.nsColor
                ]
            )
        }
        textView.textStorage?.setAttributedString(text)
        let segment = Segment(path: path, start: start, anchors: rendered?.anchors ?? [:])
        segments = [segment]
        loadedThrough = spineIndex ?? document.spine.firstIndex(of: path)
        // Only now: replacing the text moves the view, and until `segments`
        // describes the new text the reading position means nothing.
        isLoadingChapter = false
        // Even when the chapter was already on screen the fragment may
        // differ: many books put every section of a part into one XHTML
        // file and point the table of contents at anchors inside it.
        var target: Int?
        if let local = localOffset ?? fragment.flatMap({ segment.anchors[$0] }) {
            target = start + local
        }
        reveal(target, flashes: localOffset == nil)
    }

    private func reveal(_ target: Int?, flashes: Bool) {
        beginNavigation()
        scroll(to: target)
        if flashes, let target, target > 0 { flash(at: target) }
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
        //
        // Far into a very long document even that is seconds of layout on
        // the main thread (about half a second per million characters), so
        // past `exactLayoutLength` only the anchor's own stretch is laid out.
        // Its position is then the layout manager's estimate of what lies
        // above; the text shown there is the right text.
        let clamped = min(offset, max(0, (textView.textStorage?.length ?? 0) - 1))
        let start = clamped <= Self.exactLayoutLength ? 0 : clamped
        layoutManager.ensureLayout(forCharacterRange: NSRange(location: start, length: clamped - start + 1))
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
        if shownNote != nil,
           abs(textScroll.contentView.bounds.minY - noteScrollOrigin) > Self.noteScrollTolerance {
            dismissNote()
        }
        appendWhileNearEnd(mayStartOver: !isNavigating)
        guard !isNavigating, !isLoadingChapter,
              let here = position(at: characterIndex(atFraction: 0.28)) else { return }
        syncOutline(path: segments[here.segment].path, local: here.local)
    }

    /// Follows a link inside the book.
    fileprivate func navigate(to target: (path: String, fragment: String?)) {
        guard document.documents[target.path] != nil else { return }
        show(path: target.path, fragment: target.fragment) { [weak self] in
            guard let self else { return }
            let anchors = self.segments.first(where: { $0.path == target.path })?.anchors
            self.syncOutline(path: target.path, local: target.fragment.flatMap { anchors?[$0] } ?? 0)
        }
    }

    // MARK: Notes

    private func installNoteCard() {
        noteCard.isHidden = true
        noteCard.onClose = { [weak self] in self?.dismissNote() }
        noteCard.onOpen = { [weak self] in
            guard let self, let note = self.shownNote else { return }
            self.navigate(to: (note.path, note.fragment))
        }
        addSubview(noteCard)
        let preferredWidth = noteCard.widthAnchor.constraint(equalToConstant: 560)
        preferredWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            noteCard.centerXAnchor.constraint(equalTo: textScroll.centerXAnchor),
            noteCard.bottomAnchor.constraint(equalTo: textScroll.bottomAnchor, constant: -16),
            noteCard.leadingAnchor.constraint(greaterThanOrEqualTo: textScroll.leadingAnchor, constant: 20),
            preferredWidth
        ])
    }

    /// What the link at `index` says about itself, if it is a reference to a
    /// note: its own text, and whether the book marks it as one. An unmarked
    /// link counts when its text is a note's number.
    private func noteReference(at index: Int) -> (label: String, declared: Bool)? {
        guard let storage = textView.textStorage, index < storage.length else { return nil }
        let role = (storage.attribute(XHTMLAttributedBuilder.linkRoleKey, at: index, effectiveRange: nil) as? String)
            .flatMap(XHTMLAttributedBuilder.LinkRole.init(rawValue:))
        guard role != .backlink else { return nil }
        var range = NSRange()
        _ = storage.attribute(.link, at: index, longestEffectiveRange: &range,
                              in: NSRange(location: 0, length: storage.length))
        let label = storage.mutableString.substring(with: range)
        guard role == .noteReference || EPUBNote.looksLikeMarker(label) else { return nil }
        return (label, role == .noteReference)
    }

    /// Shows the note a reference points at on the card. Where the target
    /// turns out not to be a note, the link is followed as any other.
    private func showNote(path: String, fragment: String, reference: (label: String, declared: Bool)) {
        // A second click on the same reference puts the card away.
        if let shown = shownNote, shown.path == path, shown.fragment == fragment {
            dismissNote()
            return
        }
        noteToken += 1
        let token = noteToken
        // A little under the reading size: a note is an aside.
        let scale = min(textScale, 1.25) * 0.9
        let present = { [weak self] (rendered: XHTMLAttributedBuilder.Rendered?) in
            guard let self, token == self.noteToken else { return }
            guard let rendered,
                  let text = EPUBNote.text(for: fragment, in: rendered, declared: reference.declared) else {
                self.navigate(to: (path, fragment))
                return
            }
            self.noteCard.show(title: EPUBNote.title(for: reference.label), text: text)
            self.shownNote = (path, fragment)
            self.noteScrollOrigin = self.textScroll.contentView.bounds.minY
            if self.noteCard.isHidden {
                self.noteCard.alphaValue = 0
                self.noteCard.isHidden = false
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.15
                    self.noteCard.animator().alphaValue = 1
                }
            }
        }
        if let source = noteSource, source.path == path, source.scale == scale {
            present(source.rendered)
            return
        }
        let (document, theme) = (self.document, self.theme)
        Task { [weak self] in
            let rendered = try? await buildOffMain {
                Self.render(path, of: document, theme: theme, textScale: scale)
            }
            if let rendered { self?.noteSource = (path, scale, rendered) }
            present(self?.noteSource?.path == path ? self?.noteSource?.rendered : nil)
        }
    }

    private func dismissNote() {
        noteToken += 1
        shownNote = nil
        noteCard.isHidden = true
    }

    // MARK: Reading on

    /// Spine index of the next document in reading order after the last one
    /// loaded.
    private func nextSpineIndex() -> Int? {
        guard let last = loadedThrough, last + 1 < document.spine.count else { return nil }
        return document.spine[(last + 1)...].firstIndex { document.documents[$0] != nil }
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
    /// One chapter at a time, built off the main thread; when it is in, the
    /// question is asked again, so short chapters keep coming until the view
    /// is full.
    ///
    /// `mayStartOver` is for the reader's own scrolling. Filling the view
    /// stops at `maxSegments`; only someone reading on past them replaces
    /// what is loaded, or a run of very short chapters would be swapped out
    /// from under the one that was just asked for.
    private func appendWhileNearEnd(mayStartOver: Bool = false) {
        guard !isAppending, !segments.isEmpty, let storage = textView.textStorage,
              let next = nextSpineIndex(),
              characterIndex(atFraction: 1) >= storage.length - Self.appendLookahead else { return }
        let path = document.spine[next]
        if segments.count >= Self.maxSegments {
            guard mayStartOver else { return }
            // Start over from the next chapter rather than grow without bound.
            segments = []
            show(path: path, fragment: nil, spineIndex: next) { [weak self] in
                if let node = self?.nodesByPath[path]?.first { self?.select(node) }
            }
            return
        }

        isAppending = true
        let token = showToken
        let (document, theme, textScale) = (self.document, self.theme, self.textScale)
        Task { [weak self] in
            let rendered = try? await buildOffMain {
                Self.render(path, of: document, theme: theme, textScale: textScale)
            }
            guard let self else { return }
            self.isAppending = false
            // Another chapter was asked for in the meantime.
            guard token == self.showToken, let storage = self.textView.textStorage else { return }
            self.loadedThrough = next
            // A document with nothing in it adds nothing, not even a
            // separator; reading simply goes on past it.
            if let rendered, rendered.text.length > 0 {
                storage.beginEditing()
                storage.append(self.chapterSeparator())
                let start = storage.length
                storage.append(rendered.text)
                storage.endEditing()
                self.segments.append(Segment(path: path, start: start, anchors: rendered.anchors))
                // The next look at the bottom edge needs the new text laid out.
                self.textView.layoutManager?.ensureLayout(
                    forCharacterRange: NSRange(location: start, length: min(rendered.text.length, 4000)))
            }
            self.appendWhileNearEnd()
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
        // Lay out what is read, not the whole chapter: a book delivered as
        // one long document otherwise keeps the main thread laying out the
        // rest behind the first page, seconds at a time.
        layoutManager.allowsNonContiguousLayout = true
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
        if let fragment = target.fragment, document.documents[target.path] != nil,
           let reference = noteReference(at: charIndex) {
            showNote(path: target.path, fragment: fragment, reference: reference)
        } else {
            navigate(to: target)
        }
        return true
    }
}
