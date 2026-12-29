import AppKit
import Foundation

/// EPUB preview: a table of contents on the left, the chapter text on the right.
///
/// Both halves are native AppKit. The text is built by `XHTMLAttributedBuilder`
/// rather than a web view, which is what lets the same parsing serve the
/// thumbnail extension too and keeps the whole thing off WebKit.
@MainActor
public final class EPUBPreviewRenderer: PreviewRenderer {
    private let theme = Theme.editor

    public init() {}

    public func prepare(url: URL) async throws -> PreviewContent {
        // Mobipocket books share this extension and the XHTML builder, but
        // not the container format, so they get their own document and view.
        let textScale = BookTextScale.stored
        if ["mobi", "azw", "azw3", "prc"].contains(url.pathExtension.lowercased()) {
            let document = try await parseOffMain { try MOBIDocument(url: url) }
            let content = try await buildOffMain { [theme] in
                MOBIReaderView.content(of: document, theme: theme, textScale: textScale)
            }
            let view = MOBIReaderView(document: document, theme: theme, textScale: textScale, content: content)
            return PreviewContent(view: view, preferredSize: PreviewContent.documentSize)
        }

        let document = try await parseOffMain { try EPUBDocument(url: url) }
        // The first page is built before there is a view to show it in, so
        // the panel never waits on the main thread for a chapter.
        let opening = try await buildOffMain { [theme] in
            EPUBReaderView.opening(of: document, theme: theme, textScale: textScale)
        }
        let view = EPUBReaderView(document: document, theme: theme, textScale: textScale, opening: opening)
        return PreviewContent(view: view, preferredSize: PreviewContent.documentSize)
    }
}

// MARK: - The reader

@MainActor
final class EPUBReaderView: ThemedBackgroundView, PreviewReplaceable {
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
    private let textView: ReaderTextView
    private var textScroll: NSScrollView { textView.scrollView }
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

    private let notePopover = EPUBNotePopover()
    /// The note on show, as the link that opened it names it.
    private var shownNote: (path: String, fragment: String)?
    /// The click that lands on a reference closes its open popover first, so
    /// "the same note again" means "it closed a moment ago".
    private var lastClosedNote: (path: String, fragment: String, at: Date)?
    /// Counts the notes asked for; one built off the main thread that
    /// arrives after a newer request, or after the popover closed, is dropped.
    private var noteToken = 0
    /// Where the pane was scrolled to when the note came up. The note goes
    /// with its sentence: scroll on, and it is gone.
    private var noteScrollOrigin: CGFloat = 0
    /// The last document a note was read from. A book keeps its notes in one
    /// place, so the next reference very likely wants the same one.
    private var noteSource: (path: String, scale: CGFloat, rendered: XHTMLAttributedBuilder.Rendered)?
    private static let noteScrollTolerance: CGFloat = 40

    private static let sidebarWidths: ClosedRange<CGFloat> = 160...360
    private static let sidebarWidth: CGFloat = 240
    private static let textPaneMinimum: CGFloat = 240
    /// The narrowest a chapter title wraps to, however deep it is nested.
    private static let titleMinimum: CGFloat = 60

    /// What `opening(of:theme:textScale:)` prepares off the main thread: the
    /// document the book opens on, already built, and the decoded cover.
    struct Opening {
        let path: String?
        let rendered: XHTMLAttributedBuilder.Rendered?
        let cover: NSTextAttachment?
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
        self.textView = ReaderTextView(measure: .column, background: theme.background)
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

        let bar = MaterialBar()
        if !document.title.isEmpty { bar.addTitle(document.title) }
        bar.addSummary(document.summary)
        bar.install(over: [sidebarScroll, textScroll], content: split, in: self)
        barHeight = bar.barHeight
        // Closed by a click elsewhere: forget it, but leave a note being built
        // for that very click alone.
        notePopover.onClose = { [weak self] in
            guard let self else { return }
            self.lastClosedNote = self.shownNote.map { ($0.path, $0.fragment, Date()) }
            self.shownNote = nil
        }
        notePopover.onOpen = { [weak self] in
            guard let self, let note = self.shownNote else { return }
            self.navigate(to: (note.path, note.fragment))
        }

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

    /// The note must not outlive the book.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { dismissNote() }
    }

    func teardownForReplacement() { dismissNote() }

    override func layout() {
        super.layout()
        // Place the divider once, the first time there is real width to divide.
        if !didPlaceDivider, split.bounds.width > Self.sidebarWidths.lowerBound + Self.textPaneMinimum {
            didPlaceDivider = true
            // Not inside this layout pass: the split lays itself out again
            // right after and put the sidebar back at its minimum width, and
            // the resize callback then saved that minimum as the user's choice.
            isRestoringDivider = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                PaneMemory.restore(self.split, key: "epub.contents", range: Self.sidebarWidths,
                                   fallback: min(Self.sidebarWidth, self.split.bounds.width * 0.3))
                self.isRestoringDivider = false
                self.refreshSidebarLayout()
            }
        }
    }

    /// After the sidebar changes width: refit the column, tell the rows already
    /// on screen how wide they may wrap, and re-measure their heights. Rows
    /// keep the wrap width they were created with, so without this a row built
    /// for a narrower pane stays tall after the pane grows, and vice versa.
    private func refreshSidebarLayout() {
        // The outline's one column is as wide as the sidebar shows, no wider.
        // `sizeLastColumnToFit` knows the table's own padding and the source
        // list's insets; computing them by hand is how this went wrong before.
        outline.sizeLastColumnToFit()
        if let column = outline.tableColumns.first, column.width < Self.titleMinimum { column.width = Self.titleMinimum }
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
            if cell > 0 { return max(Self.titleMinimum, cell - Design.Space.xxs) }
        }
        let indent = CGFloat(outline.level(forItem: item) + 1) * outline.indentationPerLevel
        // The disclosure triangle and the source list's row insets.
        let rowChrome = Design.Space.l + Design.Space.xxs
        return max(Self.titleMinimum, outline.bounds.width - indent - rowChrome)
    }

    // MARK: Construction

    private func makeSidebar() -> NSView {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("title"))
        column.width = Self.sidebarWidth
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
        outline.indentationPerLevel = Design.Space.m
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
        scroll.pinEdges(to: sidebar)
        NSLayoutConstraint.activate([
            sidebar.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.sidebarWidths.lowerBound),
            sidebar.widthAnchor.constraint(lessThanOrEqualToConstant: Self.sidebarWidths.upperBound)
        ])
        return sidebar
    }

    private func makeTextPane() -> NSView {
        // Links inside the book move the reader; web links have no target.
        textView.delegate = self
        textScroll.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.textPaneMinimum).isActive = true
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
        var built: [String: XHTMLAttributedBuilder.Rendered] = [:]
        let first = document.spine.prefix(8).enumerated().first { index, path in
            guard !Task.isCancelled,
                  let rendered = render(path, of: document, theme: theme, textScale: textScale) else { return false }
            let isProse = rendered.text.string.trimmingCharacters(in: .whitespacesAndNewlines).count >= 400
            // The first is kept too, so a book with no prose at all does not build it twice.
            if index == 0 || isProse { built[path] = rendered }
            return isProse
        }?.element ?? document.spine.first
        let cover = document.coverImage.flatMap(EPUBImages.coverAttachment(for:))
        return Opening(path: first, rendered: first.flatMap { built[$0] }, cover: cover)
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
        style.paragraphSpacing = Design.Space.l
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
            let segment = segments[index]
            reveal(Self.target(in: segment, fragment: fragment, localOffset: localOffset)
                   ?? (index > 0 ? segment.start : nil))
            completion?()
            return
        }

        let token = showToken
        isLoadingChapter = true
        let scale = textScale
        Task { [weak self] in
            let rendered = await self?.renderAsync(path, scale: scale)
            guard let self, token == self.showToken else { return }
            self.display(path: path, rendered: rendered, fragment: fragment,
                         localOffset: localOffset, spineIndex: spineIndex)
            completion?()
        }
    }

    /// Replaces the text with one chapter and moves to the place asked for.
    private func display(path: String, rendered: XHTMLAttributedBuilder.Rendered?,
                         fragment: String?, localOffset: Int?, spineIndex: Int?) {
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
                    .font: NSFont.systemFont(ofSize: Design.TypeSize.reading * textScale),
                    .foregroundColor: NSColor.secondaryLabelColor
                ]
            )
        }
        textView.setText(text)
        let segment = Segment(path: path, start: start, anchors: rendered?.anchors ?? [:])
        segments = [segment]
        loadedThrough = spineIndex ?? document.spine.firstIndex(of: path)
        // Only now: replacing the text moves the view, and until `segments`
        // describes the new text the reading position means nothing.
        isLoadingChapter = false
        // Even when the chapter was already on screen the fragment may
        // differ: many books put every section of a part into one XHTML
        // file and point the table of contents at anchors inside it.
        reveal(Self.target(in: segment, fragment: fragment, localOffset: localOffset))
    }

    private static func target(in segment: Segment, fragment: String?, localOffset: Int?) -> Int? {
        (localOffset ?? fragment.flatMap { segment.anchors[$0] }).map { segment.start + $0 }
    }

    private func renderAsync(_ path: String, scale: CGFloat) async -> XHTMLAttributedBuilder.Rendered? {
        let (document, theme) = (self.document, self.theme)
        return try? await buildOffMain {
            Self.render(path, of: document, theme: theme, textScale: scale)
        }
    }

    private func later(ms: Int, _ body: @escaping @MainActor (EPUBReaderView) -> Void) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(ms))
            if let self { body(self) }
        }
    }

    private func reveal(_ target: Int?) {
        beginNavigation()
        scroll(to: target)
        scheduleAppendCheck()
    }

    /// The scroll tracker ignores the moves the reader makes itself, which
    /// would otherwise re-select the outline row they started from.
    private func beginNavigation() {
        isNavigating = true
        later(ms: 300) { $0.isNavigating = false }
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
        let y = max(0, rect.minY + textView.textContainerInset.height - Design.Space.xs)
        textScroll.contentView.scroll(to: NSPoint(x: 0, y: y - barHeight))
        textScroll.reflectScrolledClipView(textScroll.contentView)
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

    /// Shows the note a reference points at in a popover. Where the target
    /// turns out not to be a note, the link is followed as any other.
    private func showNote(path: String, fragment: String, reference: (label: String, declared: Bool), at index: Int) {
        // A second click on the same reference puts the note away.
        if let shown = shownNote, shown.path == path, shown.fragment == fragment {
            dismissNote()
            return
        }
        if let closed = lastClosedNote, closed.path == path, closed.fragment == fragment,
           Date().timeIntervalSince(closed.at) < 0.5 {
            lastClosedNote = nil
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
            self.notePopover.show(title: EPUBNote.title(for: reference.label), text: text,
                                  relativeTo: self.rect(ofCharacterAt: index), of: self.textView)
            self.shownNote = (path, fragment)
            self.noteScrollOrigin = self.textScroll.contentView.bounds.minY
        }
        if let source = noteSource, source.path == path, source.scale == scale {
            present(source.rendered)
            return
        }
        Task { [weak self] in
            let rendered = await self?.renderAsync(path, scale: scale)
            if let rendered { self?.noteSource = (path, scale, rendered) }
            present(self?.noteSource?.path == path ? self?.noteSource?.rendered : nil)
        }
    }

    private func dismissNote() {
        noteToken += 1
        shownNote = nil
        notePopover.close()
    }

    /// The reference's glyph, in the text view, for the popover to point at.
    private func rect(ofCharacterAt index: Int) -> NSRect {
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer else {
            return .zero
        }
        let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: index, length: 1),
                                              actualCharacterRange: nil)
        let origin = textView.textContainerOrigin
        return layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
            .offsetBy(dx: origin.x, dy: origin.y)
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
        later(ms: 120) { $0.appendWhileNearEnd() }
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
        let scale = textScale
        Task { [weak self] in
            let rendered = await self?.renderAsync(path, scale: scale)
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
        style.paragraphSpacingBefore = Design.Space.xxl
        style.paragraphSpacing = Design.Space.xxl
        return NSAttributedString(string: "\u{2022}   \u{2022}   \u{2022}\n", attributes: [
            .font: NSFont.systemFont(ofSize: Design.TypeSize.reading * textScale),
            .foregroundColor: NSColor.tertiaryLabelColor,
            .paragraphStyle: style
        ])
    }

    // MARK: Text size

    /// `-1` smaller, `1` larger, `0` back to the book's size.
    private func stepTextSize(_ step: Int) {
        guard let next = BookTextScale.next(after: textScale, step: step) else { return }
        textScale = next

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
        cell.textField?.textColor = .labelColor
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
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -Design.Space.xxs),
            field.topAnchor.constraint(equalTo: cell.topAnchor, constant: Design.Space.xxs),
            field.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -Design.Space.xxs)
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
            showNote(path: target.path, fragment: fragment, reference: reference, at: charIndex)
        } else {
            navigate(to: target)
        }
        return true
    }
}
