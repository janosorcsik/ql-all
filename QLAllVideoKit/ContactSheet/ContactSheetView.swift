import AppKit
import QLAllKit

/// The video preview: header, a strip of frames on the left, the selected
/// frame large on the right. No player: a dozen stills say what a file is
/// faster than one playing frame. Always dark, the way video is watched.
@MainActor
public final class ContactSheetView: NSView {

    private let header: ContactSheetLoader.Header
    private let url: URL
    private var items: [Item]
    private let strip = NSCollectionView()
    private let stripScroll = NSScrollView()
    private let stripLayout = NSCollectionViewFlowLayout()
    private let stage = NSImageView.filling(nil)
    private let stagePane = NSView()
    private let split = NSSplitView()
    private var summaryLabel: NSTextField?
    private var didPlaceDivider = false
    private var loadTask: Task<Void, Never>?
    private var stageTask: Task<Void, Never>?
    private var stageCache: [(index: Int, image: CGImage)] = []
    private var stageIndex: Int?
    private var didReportNoFrames = false

    /// A two-line bar, for sizing the panel before the real one is measured.
    private static let estimatedBarHeight: CGFloat = 52
    private static let stripWidth: CGFloat = 192
    private static let stripRange: ClosedRange<CGFloat> = 128...416
    private static let stripInset = Design.Margin.chrome
    private static let stageInset = Design.Margin.chrome
    /// The largest the stage asks to be: 720p, in points.
    public static let largestStage = NSSize(width: 1280, height: 720)

    private struct Item {
        let caption: String
        var image: CGImage?
    }

    public init(url: URL, header: ContactSheetLoader.Header) {
        self.header = header
        self.url = url
        var items: [Item] = header.plan.slots.map { slot in
            Item(caption: Self.caption(for: slot), image: nil)
        }
        if let cover = header.coverArt {
            items.insert(Item(caption: "Cover", image: cover), at: 0)
        }
        self.items = items
        super.init(frame: .zero)

        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor

        buildStrip()
        buildStage()
        buildSplitAndHeader()
        if header.coverArt != nil { select(0) }
        updateStripVisibility()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        loadTask?.cancel()
        stageTask?.cancel()
    }

    /// Starts decoding the frames that are still missing. Nothing is decoded
    /// until the sheet is actually shown, and a sheet whose decode was
    /// cancelled when the panel went away picks up where it stopped.
    public func resume() {
        if loadTask == nil {
            let missing = items.indices.filter { items[$0].image == nil }.map { $0 - slotOffset }
            if !missing.isEmpty { startLoading(slots: Set(missing)) }
        }
        // `cancel()` also dropped the sharp decode of the frame on the stage;
        // without this the stage keeps the soft strip tile for good.
        if stageTask == nil, let stageIndex, !stageCache.contains(where: { $0.index == stageIndex }) {
            showOnStage(stageIndex)
        }
    }

    /// Stops decoding. Call when the panel goes away; the view may outlive it.
    public func cancel() {
        loadTask?.cancel()
        loadTask = nil
        stageTask?.cancel()
        stageTask = nil
    }

    /// Index of the first frame slot in `items` (after an optional cover).
    private var slotOffset: Int { header.coverArt == nil ? 0 : 1 }

    // MARK: Construction

    private func buildSplitAndHeader() {
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        split.addArrangedSubview(stripScroll)
        split.addArrangedSubview(stagePane)
        split.setHoldingPriority(NSLayoutConstraint.Priority(rawValue: 260), forSubviewAt: 0)
        split.setHoldingPriority(NSLayoutConstraint.Priority(rawValue: 240), forSubviewAt: 1)

        var parts = header.document.videoSummaryFields + header.document.audioSummaryFields
        if header.plan.fromChapters { parts.append(Human.count(header.plan.chapterCount, "chapter")) }

        let bar = MaterialBar(dark: true)
        summaryLabel = bar.addSummary(Human.fields(parts))
        if let tracks = header.document.trackSummary { bar.addDetail(tracks) }
        bar.install(over: [stripScroll], content: split, in: self)
        stage.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: Self.stageInset).isActive = true
    }

    public override func layout() {
        super.layout()
        if !didPlaceDivider, split.bounds.width > 400 {
            didPlaceDivider = true
            if items.count > 1 {
                PaneMemory.restore(split, key: "video.strip", range: Self.stripRange, fallback: Self.stripWidth)
            } else {
                // A single picture has no strip; restoring the remembered
                // width here would open the one `init` could not yet collapse.
                split.setPosition(0, ofDividerAt: 0)
            }
        }
    }

    private func buildStrip() {
        stripLayout.scrollDirection = .vertical
        stripLayout.minimumLineSpacing = Design.Space.xs
        stripLayout.sectionInset = NSEdgeInsets(top: Design.Space.xs, left: Self.stripInset,
                                                bottom: Design.Space.xs, right: Self.stripInset)
        fitTiles(toStripWidth: Self.stripWidth)

        strip.collectionViewLayout = stripLayout
        strip.dataSource = self
        strip.delegate = self
        strip.isSelectable = true
        strip.allowsEmptySelection = false
        strip.allowsMultipleSelection = false
        strip.backgroundColors = [.clear]
        strip.register(Tile.self, forItemWithIdentifier: Tile.identifier)

        stripScroll.documentView = strip
        stripScroll.hasVerticalScroller = true
        stripScroll.hasHorizontalScroller = false
        stripScroll.autohidesScrollers = true
        stripScroll.drawsBackground = false
        stripScroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stripScroll.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.stripRange.lowerBound),
            stripScroll.widthAnchor.constraint(lessThanOrEqualToConstant: Self.stripRange.upperBound)
        ])
    }

    /// Tiles fill the strip's width. Landscape video: width from the strip,
    /// height from the aspect. Portrait (phone clips) the other way round,
    /// so a tall frame does not eat the strip.
    private func fitTiles(toStripWidth width: CGFloat) {
        let pictureWidth = max(Design.Space.xxl, width - 2 * Self.stripInset - 2 * Tile.ring)
        var picture = NSSize(width: pictureWidth, height: (pictureWidth / header.aspectRatio).rounded())
        if header.aspectRatio < 4.0 / 3.0, picture.height > 160 {
            picture = NSSize(width: (160 * header.aspectRatio).rounded(), height: 160)
        }
        let size = NSSize(width: picture.width + 2 * Tile.ring,
                          height: picture.height + Tile.ring + Tile.captionHeight)
        guard size != stripLayout.itemSize else { return }
        stripLayout.itemSize = size
        stripLayout.invalidateLayout()
    }

    private func buildStage() {
        // A pixel-sized frame must never size the panel: `stage` asks for nothing.
        stage.translatesAutoresizingMaskIntoConstraints = false
        stagePane.translatesAutoresizingMaskIntoConstraints = false
        stagePane.addSubview(stage)
        // The top is pinned to the bar in buildSplitAndHeader.
        NSLayoutConstraint.activate([
            stage.leadingAnchor.constraint(equalTo: stagePane.leadingAnchor, constant: Self.stageInset),
            stage.trailingAnchor.constraint(equalTo: stagePane.trailingAnchor, constant: -Self.stageInset),
            stage.bottomAnchor.constraint(equalTo: stagePane.bottomAnchor, constant: -Self.stageInset),
        ])
    }

    // MARK: Loading

    private func startLoading(slots: Set<Int>) {
        let plan = header.plan
        let url = url
        let isFirstRun = slots.count == plan.slots.count
        loadTask = Task { [weak self] in
            var delivered = 0
            for await frame in ContactSheetLoader.frames(url: url, plan: plan, only: slots) {
                guard !Task.isCancelled, let self else { return }
                self.deliver(frame.image, toSlot: frame.index)
                delivered += 1
            }
            guard !Task.isCancelled, let self else { return }
            if isFirstRun, delivered == 0, self.header.coverArt == nil, !self.didReportNoFrames {
                // Every seek failed: a broken index or a codec this build does
                // not carry. Say so instead of leaving a grid of grey boxes.
                // Once: every hide and show of the panel is a "first run" again.
                self.didReportNoFrames = true
                if let label = self.summaryLabel {
                    label.stringValue = Human.fields([label.stringValue, "no decodable frames"])
                }
            }
            self.updateStripVisibility()
        }
    }

    private func deliver(_ image: CGImage, toSlot slot: Int) {
        let index = slot + slotOffset
        guard items.indices.contains(index) else { return }
        items[index].image = image
        // A tile that is on screen fades the frame in over its placeholder;
        // one that is scrolled away just gets the model update and shows the
        // frame the moment it appears — it was never a placeholder to the eye.
        let path = IndexPath(item: index, section: 0)
        if let tile = strip.item(at: path) as? Tile {
            tile.reveal(image)
        } else {
            strip.reloadItems(at: [path])
        }
        // First real frame becomes the stage picture unless the user (or the
        // cover) already picked one.
        if stageIndex == nil { select(index) }
    }

    private func select(_ index: Int) {
        strip.selectionIndexPaths = [IndexPath(item: index, section: 0)]
        showOnStage(index)
    }

    /// Largest stage picture worth decoding: a 1280 pt stage on a Retina screen.
    /// Larger sources are scaled down inside `sws_scale`, so a 4K frame costs
    /// 11 MB, not 33. The height cap is what bounds a portrait 2160×3840 clip,
    /// which the width alone would let through whole.
    private nonisolated static let stageMaxWidth = 2560
    private nonisolated static let stageMaxHeight = 1600
    private static let stageCacheLimit = 3

    private var isHDR: Bool { header.document.isHDR || header.document.isDolbyVision }

    /// Shows the tile's small frame at once, then swaps in a sharper decode of
    /// the same moment. The tile image is 640 px wide for the strip's sake and
    /// looks soft stretched across the stage.
    private func showOnStage(_ index: Int) {
        stageTask?.cancel()
        stageTask = nil
        guard items.indices.contains(index) else { return }
        stageIndex = index

        if let cached = stageCache.first(where: { $0.index == index }) {
            setStage(cached.image)
            return
        }
        if let small = items[index].image { setStage(small) }

        // The cover is already as sharp as it will get.
        let slotIndex = index - slotOffset
        guard slotIndex >= 0, slotIndex < header.plan.slots.count else { return }
        let time = header.plan.slots[slotIndex].time
        let url = url
        stageTask = Task { [weak self] in
            let image = await Self.decodeStage(url: url, time: time)
            guard !Task.isCancelled, let self, let image else { return }
            self.stageCache.removeAll { $0.index == index }
            self.stageCache.append((index, image))
            if self.stageCache.count > Self.stageCacheLimit { self.stageCache.removeFirst() }
            self.setStage(image)
        }
    }

    private func setStage(_ image: CGImage) {
        stage.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        stage.preferredImageDynamicRange = isHDR ? .high : .standard
    }

    /// `@concurrent`: the seek and decode must not run on the main actor. A new
    /// `MediaFile` per call because one instance is single-task only, and the
    /// task's cancellation reaches into FFmpeg through its interrupt callback.
    @concurrent
    private nonisolated static func decodeStage(url: URL, time: Double) async -> CGImage? {
        guard let file = try? MediaFile(url: url) else { return nil }
        return file.frame(at: time, maxWidth: stageMaxWidth, maxHeight: stageMaxHeight,
                          deadline: ContinuousClock.now + .seconds(4))
    }

    private func updateStripVisibility() {
        let shouldShow = items.count > 1
        guard split.isSubviewCollapsed(stripScroll) == shouldShow else { return }
        split.setPosition(shouldShow ? Self.stripWidth : 0, ofDividerAt: 0)
    }

    // MARK: Sizing

    /// The video at up to `largestStage`, plus the strip, the bar and the margins.
    public static func preferredSize(for header: ContactSheetLoader.Header) -> NSSize {
        let totalItems = header.plan.slots.count + (header.coverArt != nil ? 1 : 0)
        let thinDivider: CGFloat = 1
        let stripW = totalItems > 1 ? stripWidth + thinDivider : 0
        let chrome = NSSize(width: stripW + 2 * stageInset, height: estimatedBarHeight + 2 * stageInset)

        // Max stage area that fits comfortably on screen.
        let screen = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
        let maxW = min(largestStage.width, screen.width - chrome.width)
        let maxH = min(largestStage.height, screen.height - chrome.height)

        var stageW = maxW
        var stageH = (stageW / header.aspectRatio).rounded()
        if stageH > maxH {
            stageH = maxH
            stageW = (stageH * header.aspectRatio).rounded()
        }
        return NSSize(width: stageW + chrome.width, height: stageH + chrome.height)
    }

    // MARK: Captions

    private static func caption(for slot: ContactSheetPlan.Slot) -> String {
        let time = Human.timecode(slot.time)
        if let title = slot.title, !title.isEmpty { return Human.fields([time, title]) }
        if let number = slot.chapterNumber { return Human.fields([time, "Chapter \(number)"]) }
        return time
    }
}

// MARK: - Split view

extension ContactSheetView: NSSplitViewDelegate {
    public func splitViewDidResizeSubviews(_ notification: Notification) {
        let width = stripScroll.bounds.width
        fitTiles(toStripWidth: width)
        // A collapsed strip is not a width the user chose: a one-frame video
        // would otherwise overwrite the dragged width with zero.
        if didPlaceDivider, !split.isSubviewCollapsed(stripScroll), width >= Self.stripRange.lowerBound {
            PaneMemory.remember(width, for: "video.strip")
        }
    }

    public func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool {
        subview === stripScroll
    }
}

// MARK: - Collection view

extension ContactSheetView: NSCollectionViewDataSource, NSCollectionViewDelegate {

    public func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        items.count
    }

    public func collectionView(_ collectionView: NSCollectionView,
                               itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let tile = collectionView.makeItem(withIdentifier: Tile.identifier, for: indexPath) as! Tile
        let item = items[indexPath.item]
        tile.isHDR = isHDR
        tile.configure(image: item.image, caption: item.caption)
        return tile
    }

    public func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        guard let index = indexPaths.first?.item else { return }
        showOnStage(index)
    }
}

// MARK: - Tile

/// One strip entry: frame (or a placeholder until it lands) plus caption.
/// The selection ring is the tile's own background showing around the picture.
@MainActor
private final class Tile: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("ContactSheetTile")
    static let ring: CGFloat = 2
    static let captionHeight = Design.Space.m

    private let picture = NSImageView()
    private let caption = NSTextField(labelWithString: "")

    /// HDR frames get the constrained range in the strip so a dozen bright
    /// tiles do not glare next to the stage, which gets the full range.
    var isHDR = false {
        didSet { picture.preferredImageDynamicRange = isHDR ? .constrainedHigh : .standard }
    }

    override func loadView() {
        view = NSView()
        // Colours resolve before the tile joins the dark sheet; resolve them
        // dark from the start.
        view.appearance = NSAppearance(named: .darkAqua)
        view.wantsLayer = true
        view.layer?.cornerRadius = Design.Radius.block
        view.layer?.cornerCurve = .continuous

        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.wantsLayer = true
        picture.layer?.cornerRadius = Design.Radius.block - Self.ring
        picture.layer?.cornerCurve = .continuous
        picture.layer?.masksToBounds = true
        picture.translatesAutoresizingMaskIntoConstraints = false

        caption.font = Human.digits(.caption1)
        caption.textColor = .secondaryLabelColor
        caption.lineBreakMode = .byTruncatingTail
        caption.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(picture)
        view.addSubview(caption)
        NSLayoutConstraint.activate([
            picture.topAnchor.constraint(equalTo: view.topAnchor, constant: Self.ring),
            picture.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Self.ring),
            picture.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Self.ring),
            picture.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -Self.captionHeight),
            caption.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Design.Space.xxs),
            caption.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Design.Space.xxs),
            caption.centerYAnchor.constraint(equalTo: view.bottomAnchor, constant: -Self.captionHeight / 2),
        ])
    }

    func configure(image: CGImage?, caption text: String) {
        caption.stringValue = text
        picture.alphaValue = 1
        picture.image = image.map(Self.image)
        applyColors()
    }

    /// A decoded frame landing in a visible tile fades in over its placeholder.
    func reveal(_ image: CGImage) {
        let picture = self.picture
        picture.alphaValue = 0
        picture.image = Self.image(image)
        Design.Motion.fade({ picture.alphaValue = 1 }, completion: { [weak self] in
            MainActor.assumeIsolated { self?.applyColors() }
        })
    }

    override var isSelected: Bool {
        didSet { applyColors() }
    }

    override var highlightState: NSCollectionViewItem.HighlightState {
        didSet { applyColors() }
    }

    private func applyColors() {
        let on = isSelected || highlightState == .forSelection
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            view.layer?.backgroundColor = on ? NSColor.controlAccentColor.cgColor : nil
            picture.layer?.backgroundColor = picture.image == nil ? Design.fill.cgColor : nil
        }
    }

    private static func image(_ image: CGImage) -> NSImage {
        NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}
