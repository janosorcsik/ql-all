import AppKit
import Foundation

@MainActor
public final class EPUBPreviewRenderer: PreviewRenderer {
    private let theme = Theme.editor

    public init() {}

    public func prepare(url: URL) async throws -> PreviewContent {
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
        // Built before the view exists so the panel never waits on the main thread.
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
    /// A class: `NSOutlineView` needs item identity.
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
    /// Programmatic scrolls must land this far above their target.
    private var barHeight: CGFloat = 0
    private var didPlaceDivider = false
    private var isRestoringDivider = false
    /// One chapter's stretch of the text storage; several may be loaded, in spine order.
    private struct Segment {
        let path: String
        /// After the cover or separator.
        let start: Int
        /// Offsets are within the chapter.
        var anchors: [String: Int]
    }
    private var segments: [Segment] = []
    private var isAppending = false
    /// An index, not a path: a spine may name the same document twice.
    private var loadedThrough: Int?
    /// Drops off-main builds that arrive after a newer request.
    private var showToken = 0
    /// While set, the old text's position must not pull the outline selection back.
    private var isLoadingChapter = false
    private let cover: NSTextAttachment?
    /// Past this, the next chapter replaces the loaded ones: decoded images cost memory.
    private static let maxSegments = 10
    /// Characters below the visible bottom edge.
    private static let appendLookahead = 1500
    /// About a quarter of a second of layout.
    private static let exactLayoutLength = 500_000
    private let nodesByPath: [String: [Node]]
    private var coverPath: String?
    private var textScale: CGFloat
    /// Keeps the scroll tracker and selection handler from answering their own echo.
    private var isNavigating = false
    private var isSyncingSelection = false

    private let notePopover = EPUBNotePopover()
    private var shownNote: (path: String, fragment: String)?
    /// A click on the reference closes its popover first, so "same note again" means "just closed".
    private var lastClosedNote: (path: String, fragment: String, at: Date)?
    private var noteToken = 0
    /// Scrolling away from here dismisses the note.
    private var noteScrollOrigin: CGFloat = 0
    /// Books keep notes in one place, so the next reference likely wants the same document.
    private var noteSource: (path: String, scale: CGFloat, rendered: XHTMLAttributedBuilder.Rendered)?
    private static let noteScrollTolerance: CGFloat = 40

    private static let sidebarWidths: ClosedRange<CGFloat> = 160...360
    private static let sidebarWidth: CGFloat = 240
    private static let textPaneMinimum: CGFloat = 240
    private static let titleMinimum: CGFloat = 60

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
        // The split starts at zero size; with equal holding priorities AppKit gives the
        // growth to the first subview, so the sidebar would take the whole width.
        split.setHoldingPriority(NSLayoutConstraint.Priority(rawValue: 260), forSubviewAt: 0)
        split.setHoldingPriority(NSLayoutConstraint.Priority(rawValue: 240), forSubviewAt: 1)

        let bar = MaterialBar()
        if !document.title.isEmpty { bar.addTitle(document.title) }
        bar.addSummary(document.summary)
        bar.install(over: [sidebarScroll, textScroll], content: split, in: self)
        barHeight = bar.barHeight
        // Leave a note being built for the closing click alone.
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

        // expandItem is a no-op until the data source has been asked once.
        outline.reloadData()
        expandAll()
        showFirstChapter(opening)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { dismissNote() }
    }

    func teardownForReplacement() { dismissNote() }

    override func layout() {
        super.layout()
        if !didPlaceDivider, split.bounds.width > Self.sidebarWidths.lowerBound + Self.textPaneMinimum {
            didPlaceDivider = true
            // Not inside this layout pass: the split would reset the sidebar to its minimum
            // and the resize callback would save that as the user's choice.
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

    /// Rows keep the wrap width they were created with, so they must be re-measured on resize.
    private func refreshSidebarLayout() {
        // `sizeLastColumnToFit` accounts for the table padding and source-list insets.
        outline.sizeLastColumnToFit()
        if let column = outline.tableColumns.first, column.width < Self.titleMinimum { column.width = Self.titleMinimum }
        outline.enumerateAvailableRowViews { rowView, row in
            guard let cell = rowView.view(atColumn: 0) as? NSTableCellView,
                  let item = outline.item(atRow: row) else { return }
            cell.textField?.preferredMaxLayoutWidth = wrapWidth(for: item)
        }
        outline.noteHeightOfRows(withIndexesChanged: IndexSet(0..<outline.numberOfRows))
    }

    /// The cell's frame is the truth; the arithmetic is only for rows not laid out yet.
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
        outline.style = .sourceList
        // Long chapter titles wrap to two lines; the full title is in the tooltip.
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

    /// Callers go through `buildOffMain`.
    private nonisolated static func render(_ path: String, of document: EPUBDocument, theme: Theme,
                                           textScale: CGFloat) -> XHTMLAttributedBuilder.Rendered? {
        guard let data = document.documents[path] else { return nil }
        return XHTMLAttributedBuilder.build(
            data, theme: theme,
            context: .init(chapterPath: path, images: document.images, textScale: textScale))
    }

    nonisolated static func opening(of document: EPUBDocument, theme: Theme, textScale: CGFloat) -> Opening {
        // The first spine document is often an image-only cover wrapper; open on the first
        // with real prose instead, falling back to the first.
        var built: [String: XHTMLAttributedBuilder.Rendered] = [:]
        let first = document.spine.prefix(8).enumerated().first { index, path in
            guard !Task.isCancelled,
                  let rendered = render(path, of: document, theme: theme, textScale: textScale) else { return false }
            let isProse = rendered.text.string.trimmingCharacters(in: .whitespacesAndNewlines).count >= 400
            // Kept so a book with no prose does not build it twice.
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

        if let node = nodesByPath[first]?.first ?? roots.first {
            select(node)
        }
    }

    /// `nil` when the page already opens with a picture.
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

    /// Scrolls to a loaded chapter or builds it off main. `localOffset` restores the word
    /// after a rebuild; `spineIndex` disambiguates repeated spine paths.
    private func show(path: String, fragment: String?,
                      localOffset: Int? = nil, spineIndex: Int? = nil,
                      then completion: (() -> Void)? = nil) {
        showToken += 1
        dismissNote()
        if let index = segments.firstIndex(where: { $0.path == path }) {
            isLoadingChapter = false
            // `nil` is the very top, cover included.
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
        // Only now: until `segments` describes the new text, the reading position means nothing.
        isLoadingChapter = false
        // Many books put several TOC sections into one XHTML file, reached by fragment.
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

        // Lay out only up to the anchor (~0.5 s per million characters); past
        // `exactLayoutLength` only the anchor's stretch, positioned by TextKit's estimate.
        let clamped = min(offset, max(0, (textView.textStorage?.length ?? 0) - 1))
        let start = clamped <= Self.exactLayoutLength ? 0 : clamped
        layoutManager.ensureLayout(forCharacterRange: NSRange(location: start, length: clamped - start + 1))
        let glyphs = layoutManager.glyphRange(
            forCharacterRange: NSRange(location: clamped, length: 0),
            actualCharacterRange: nil
        )
        let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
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

    private func characterIndex(atFraction fraction: CGFloat) -> Int {
        let visible = textScroll.documentVisibleRect
        let y = visible.minY + barHeight + (visible.height - barHeight) * fraction
        return textView.characterIndexForInsertion(at: NSPoint(x: textView.bounds.midX, y: y))
    }

    /// The cover and separators count with the chapter after them.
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

    fileprivate func navigate(to target: (path: String, fragment: String?)) {
        guard document.documents[target.path] != nil else { return }
        show(path: target.path, fragment: target.fragment) { [weak self] in
            guard let self else { return }
            let anchors = self.segments.first(where: { $0.path == target.path })?.anchors
            self.syncOutline(path: target.path, local: target.fragment.flatMap { anchors?[$0] } ?? 0)
        }
    }

    // MARK: Notes

    /// An unmarked link counts when its text is a note's number.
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

    /// Follows the link normally when the target is not a note.
    private func showNote(path: String, fragment: String, reference: (label: String, declared: Bool), at index: Int) {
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

    private func nextSpineIndex() -> Int? {
        guard let last = loadedThrough, last + 1 < document.spine.count else { return nil }
        return document.spine[(last + 1)...].firstIndex { document.documents[$0] != nil }
    }

    /// A chapter that fits the view never scrolls, so no scroll event would append.
    private func scheduleAppendCheck() {
        later(ms: 120) { $0.appendWhileNearEnd() }
    }

    /// `mayStartOver` is only for user scrolling; otherwise a run of short chapters
    /// could be swapped out from under the one just asked for.
    private func appendWhileNearEnd(mayStartOver: Bool = false) {
        guard !isAppending, !segments.isEmpty, let storage = textView.textStorage,
              let next = nextSpineIndex(),
              characterIndex(atFraction: 1) >= storage.length - Self.appendLookahead else { return }
        let path = document.spine[next]
        if segments.count >= Self.maxSegments {
            guard mayStartOver else { return }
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
            guard token == self.showToken, let storage = self.textView.textStorage else { return }
            self.loadedThrough = next
            if let rendered, rendered.text.length > 0 {
                storage.beginEditing()
                storage.append(self.chapterSeparator())
                let start = storage.length
                storage.append(rendered.text)
                storage.endEditing()
                self.segments.append(Segment(path: path, start: start, anchors: rendered.anchors))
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

    private func stepTextSize(_ step: Int) {
        guard let next = BookTextScale.next(after: textScale, step: step) else { return }
        textScale = next

        let index = characterIndex(atFraction: 0.02)
        guard let here = position(at: index) else { return }
        let chapter = segments[here.segment]
        segments = []
        show(path: chapter.path, fragment: nil, localOffset: index >= chapter.start ? here.local : nil)
    }

    private static func tree(from chapters: [EPUBDocument.Chapter]) -> [Node] {
        var roots: [Node] = []
        var path: [Node] = []
        for chapter in chapters {
            let node = Node(chapter)
            // Sloppy books jump depth by more than one.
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
        // A wrapping label needs this to wrap in its intrinsic size.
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
        // A truncating line-break mode silently makes the field single-line.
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
