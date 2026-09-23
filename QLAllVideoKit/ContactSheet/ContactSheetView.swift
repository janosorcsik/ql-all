import AppKit
import QLAllKit

/// The video preview: header, a vertical strip of frames on the left, the
/// selected frame large on the right. QuickLookVideo's arrangement.
///
/// No player. A Quick Look panel is for finding out *what* a file is, and ten
/// stills answer that faster than one playing frame with a transport bar —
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
    private var hasSelection = false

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
        var items: [Item] = header.plan.slots.enumerated().map { index, slot in
            Item(caption: Self.caption(for: slot, index: index, plan: header.plan), image: nil)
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
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { loadTask?.cancel() }

    /// Starts decoding the frames that are still missing. Nothing is decoded
    /// until the sheet is actually shown, and a sheet whose decode was
    /// cancelled when the panel went away picks up where it stopped.
    public func resume() {
        guard loadTask == nil else { return }
        let missing = items.indices.filter { items[$0].image == nil }.map { $0 - slotOffset }
        guard !missing.isEmpty else { return }
        startLoading(slots: Set(missing))
    }

    /// Stops decoding. Call when the panel goes away; the view may outlive it.
    public func cancel() {
        loadTask?.cancel()
        loadTask = nil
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
        if header.plan.fromChapters { parts.append(Human.count(header.plan.slots.count, "chapter")) }

        let bar = MaterialBar(theme: .asciiArt)
        bar.appearance = NSAppearance(named: .darkAqua)
        bar.addTitle(header.document.url.lastPathComponent).lineBreakMode = .byTruncatingMiddle
        let summary = bar.addSummary(Human.fields(parts))
        summary.font = Human.digits(.subheadline, weight: .medium)
        summaryLabel = summary
        bar.install(over: [stripScroll], content: split, in: self)
        barHeight = bar.barHeight
        stageTop.constant = barHeight + 8
    }

    public override func layout() {
        super.layout()
        if !didPlaceDivider, split.bounds.width > 400 {
            didPlaceDivider = true
            PaneMemory.restore(split, key: "video.strip", range: Self.stripRange, fallback: Self.stripWidth)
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
    private lazy var stageTop = stage.topAnchor.constraint(equalTo: stagePane.topAnchor, constant: Self.headerHeight + 8)

    private func buildStage() {
        stage.imageScaling = .scaleProportionallyUpOrDown
        stage.imageAlignment = .alignCenter
        stage.translatesAutoresizingMaskIntoConstraints = false
        stagePane.translatesAutoresizingMaskIntoConstraints = false
        stagePane.addSubview(stage)
        NSLayoutConstraint.activate([
            stageTop,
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
            if isFirstRun, delivered == 0, self.header.coverArt == nil {
                // Every seek failed: a broken index or a codec this build does
                // not carry. Say so instead of leaving ten grey boxes.
                self.summaryLabel?.stringValue += "  ·  no decodable frames"
            }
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

    private func showOnStage(_ index: Int) {
        guard let image = items[index].image else { return }
        stage.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    // MARK: Sizing

    /// Preferred panel size: the video at up to 1280×720 plus the strip and
    /// header, so the stage shows the frame at a sensible size on first open.
    public static func preferredSize(for header: ContactSheetLoader.Header) -> NSSize {
        var width: CGFloat = 1280
        var height = (width / header.aspectRatio).rounded()
        if height > 720 { height = 720; width = (height * header.aspectRatio).rounded() }
        return NSSize(width: width + stripWidth + 16, height: height + headerHeight + 24)
    }

    // MARK: Captions

    private static func caption(for slot: ContactSheetPlan.Slot, index: Int, plan: ContactSheetPlan) -> String {
        let time = VideoDocument.timecode(slot.time)
        if let title = slot.title, !title.isEmpty { return "\(time)  \(title)" }
        if plan.fromChapters { return "\(time)  Chapter \(index + 1)" }
        return time
    }
}

// MARK: - Split view

extension ContactSheetView: NSSplitViewDelegate {
    public func splitViewDidResizeSubviews(_ notification: Notification) {
        let width = stripScroll.bounds.width
        fitTiles(toStripWidth: width)
        if didPlaceDivider { PaneMemory.remember(width, for: "video.strip") }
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
    /// placeholder to picture was a small jolt, ten times per video, so the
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
