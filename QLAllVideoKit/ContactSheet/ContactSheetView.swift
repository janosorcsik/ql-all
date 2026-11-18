import AppKit
import QLAllKit

/// The video preview: header, a vertical strip of frames on the left, the
/// selected frame large on the right. QuickLookVideo's arrangement.
///
/// No player. A Quick Look panel is for finding out *what* a file is, and a
/// dozen stills answer that faster than one playing frame with a transport bar —
/// with no audio to tear down and no decoder to keep warm. The strip fills in
/// as frames decode; click or arrow-key through it, the big picture follows.
@MainActor
public final class ContactSheetView: NSView {

    private let header: ContactSheetLoader.Header
    private let url: URL
    private var items: [Item]
    private let strip = NSCollectionView()
    private let stripScroll = NSScrollView()
    private let stripLayout = NSCollectionViewFlowLayout()
    private let stage = NSImageView()
    private let split = NSSplitView()
    private var summaryLabel: NSTextField?
    private var barHeight: CGFloat = 0
    private var didPlaceDivider = false
    private var loadTask: Task<Void, Never>?
    private var stageTask: Task<Void, Never>?
    private var stageCache: [(index: Int, image: CGImage)] = []
    private var stageIndex: Int?
    private var hasSelection = false
    private var didReportNoFrames = false

    // Layout constants, in points. The default strip width is
    // QuickLookVideo's: 170 pt tiles, 160 pt image plus a 10 pt gutter. The
    // strip is a split-view pane, so the user can drag it wider or narrower
    // and the tiles follow.
    private static let headerHeight: CGFloat = 58
    private static let stripWidth: CGFloat = 190
    private static let stripRange: ClosedRange<CGFloat> = 120...420
    private static let stripInset: CGFloat = 15
    private static let captionHeight: CGFloat = 16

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

        // The same bar every other group has, pinned to the dark appearance
        // because the sheet is black in every appearance — a video is viewed
        // on black the way a photo is viewed on white.
        var parts = header.document.videoSummaryFields
        let audio = header.document.audioSummaryFields
        if !audio.isEmpty { parts.append(audio.joined(separator: " · ")) }
        if header.plan.fromChapters { parts.append(Human.count(header.plan.chapterCount, "chapter")) }

        let bar = MaterialBar(theme: .asciiArt)
        bar.appearance = NSAppearance(named: .darkAqua)
        let summary = bar.addSummary(Human.fields(parts))
        summary.font = Human.digits(.subheadline, weight: .medium)
        summaryLabel = summary
        if let tracks = header.document.trackSummary { bar.addDetail(tracks) }
        bar.install(over: [stripScroll], content: split, in: self)
        barHeight = bar.barHeight
        // Pin the stage's top to the bar's bottom so it always clears the
        // header exactly, regardless of what barHeight measures to.
        stage.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 8).isActive = true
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
        stripLayout.minimumLineSpacing = 8
        stripLayout.sectionInset = NSEdgeInsets(top: 8, left: Self.stripInset, bottom: 8, right: Self.stripInset)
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
        let imageWidth = max(60, width - 2 * Self.stripInset)
        let size: NSSize
        if header.aspectRatio >= 4.0 / 3.0 {
            size = NSSize(width: imageWidth,
                          height: (imageWidth / header.aspectRatio).rounded() + Self.captionHeight)
        } else {
            let imageHeight = min(160, (imageWidth / header.aspectRatio).rounded())
            size = NSSize(width: (imageHeight * header.aspectRatio).rounded(),
                          height: imageHeight + Self.captionHeight)
        }
        guard size != stripLayout.itemSize else { return }
        stripLayout.itemSize = size
        stripLayout.invalidateLayout()
    }

    private let stagePane = NSView()

    private func buildStage() {
        stage.imageScaling = .scaleProportionallyUpOrDown
        stage.imageAlignment = .alignCenter
        stage.translatesAutoresizingMaskIntoConstraints = false
        // An NSImageView asks for its image's own size (compression resistance
        // 750) and the stage holds pixel-sized frames, so left alone it makes
        // the whole panel as big as the video: a 720×1280 clip grows the
        // window to 665×1214 pt and Quick Look, which caps it at the screen,
        // clips the header and the picture. The picture must follow the pane,
        // never the other way round.
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            stage.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: axis)
            stage.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: axis)
        }
        stagePane.translatesAutoresizingMaskIntoConstraints = false
        stagePane.addSubview(stage)
        // Constraints without a top anchor — the top is added in
        // buildSplitAndHeader once the bar's bottomAnchor is known.
        NSLayoutConstraint.activate([
            stage.leadingAnchor.constraint(equalTo: stagePane.leadingAnchor, constant: 8),
            stage.trailingAnchor.constraint(equalTo: stagePane.trailingAnchor, constant: -16),
            stage.bottomAnchor.constraint(equalTo: stagePane.bottomAnchor, constant: -16),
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
                self.summaryLabel?.stringValue += "  ·  no decodable frames"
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
        if !hasSelection { select(index) }
    }

    private func select(_ index: Int) {
        hasSelection = true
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

    /// Preferred panel size: the video at up to 1280×720 (landscape) or
    /// 405×720 (portrait) plus the strip and header.
    public static func preferredSize(for header: ContactSheetLoader.Header) -> NSSize {
        let totalItems = header.plan.slots.count + (header.coverArt != nil ? 1 : 0)
        let stripW = totalItems > 1 ? stripWidth : 0
        let chrome = NSSize(width: stripW + 16, height: headerHeight + 24)

        // Max stage area that fits comfortably on screen.
        let screen = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
        let maxW = min(1280, screen.width  - chrome.width)
        let maxH = min(720,  screen.height - chrome.height)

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
        let time = VideoDocument.timecode(slot.time)
        if let title = slot.title, !title.isEmpty { return "\(time)  \(title)" }
        if let number = slot.chapterNumber { return "\(time)  Chapter \(number)" }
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
        hasSelection = true
        showOnStage(index)
    }
}

// MARK: - Tile

/// One strip entry: frame (or a dim placeholder until it lands) plus caption.
@MainActor
private final class Tile: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("ContactSheetTile")

    private let picture = NSImageView()
    private let caption = NSTextField(labelWithString: "")

    /// Set by the data source before `configure`. HDR frames get the
    /// constrained range in the strip so a dozen bright tiles do not glare next to
    /// the stage, which gets the full range.
    var isHDR = false {
        didSet { picture.preferredImageDynamicRange = isHDR ? .constrainedHigh : .standard }
    }

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        view.layer?.cornerRadius = 5
        view.layer?.masksToBounds = true

        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.imageAlignment = .alignCenter
        picture.wantsLayer = true
        picture.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.06).cgColor
        picture.layer?.cornerRadius = 4
        picture.layer?.masksToBounds = true
        picture.translatesAutoresizingMaskIntoConstraints = false

        caption.font = Human.digits(.caption1)
        caption.textColor = NSColor.white.withAlphaComponent(0.7)
        caption.lineBreakMode = .byTruncatingTail
        caption.translatesAutoresizingMaskIntoConstraints = false

        // Explicit heights: an NSImageView's intrinsic size is its image, and
        // Auto Layout was happy to satisfy that by squeezing the caption to
        // zero. The caption owns a fixed band at the bottom; the picture gets
        // the rest.
        caption.setContentCompressionResistancePriority(.required, for: .vertical)
        view.addSubview(picture)
        view.addSubview(caption)
        NSLayoutConstraint.activate([
            picture.topAnchor.constraint(equalTo: view.topAnchor, constant: 2),
            picture.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 2),
            picture.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -2),
            picture.bottomAnchor.constraint(equalTo: caption.topAnchor, constant: -1),
            caption.heightAnchor.constraint(equalToConstant: 14),
            caption.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            caption.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            caption.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -1),
        ])
    }

    func configure(image: CGImage?, caption text: String) {
        caption.stringValue = text
        picture.alphaValue = 1
        if let image {
            picture.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
            picture.layer?.backgroundColor = NSColor.black.cgColor
        } else {
            picture.image = nil
            picture.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.06).cgColor
        }
        applySelection()
    }

    /// A decoded frame landing in a visible tile. The hard cut from grey
    /// placeholder to picture was a small jolt, a dozen times per video, so the
    /// frame fades in — 200 ms, strong ease-out — unless the user has asked
    /// for reduced motion, in which case it simply appears.
    func reveal(_ image: CGImage) {
        let picture = self.picture
        let nsImage = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            picture.image = nsImage
            picture.layer?.backgroundColor = NSColor.black.cgColor
            return
        }
        picture.alphaValue = 0
        picture.image = nsImage
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
            picture.animator().alphaValue = 1
        }, completionHandler: {
            MainActor.assumeIsolated {
                picture.layer?.backgroundColor = NSColor.black.cgColor
            }
        })
    }

    override var isSelected: Bool {
        didSet { applySelection() }
    }

    override var highlightState: NSCollectionViewItem.HighlightState {
        didSet { applySelection() }
    }

    private func applySelection() {
        let on = isSelected || highlightState == .forSelection
        view.layer?.backgroundColor = on ? NSColor.controlAccentColor.withAlphaComponent(0.35).cgColor : nil
    }
}
