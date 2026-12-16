import AppKit
import QLAllKit
import QLAllVideoKit
import Quartz

/// Video preview: a contact sheet, not a player.
///
/// Space on a video answers "what is this file" — a dozen frames, one per
/// chapter or evenly spread, plus resolution, codec, duration and audio in the
/// header. Nothing plays, so nothing has to be paused, muted or torn down when
/// the panel goes away; the only lifecycle concern is cancelling the decode
/// queue.
///
/// It deliberately does not go through `PreviewHostController`: the tiles fill
/// in after the view is on screen, which that base class's synchronous
/// "renderer hands back a finished view" contract has no room for.
final class PreviewViewController: NSViewController, QLPreviewingController {

    private var sheet: ContactSheetView?
    private var currentURL: URL?

    /// Compact mode: a single frame instead of the grid.
    ///
    /// Finder's column view (max 560 pt wide) and the Get Info panel (128 pt
    /// high) also ask for a preview, and a grid in a 200 pt strip is noise. Under
    /// these thresholds (QuickLookVideo's, measured against those two hosts) the
    /// pane shows the same still the Finder icon uses.
    private static let compactWidth: CGFloat = 600
    private static let compactHeight: CGFloat = 160
    private var stillView: NSImageView?
    private var stillTask: Task<Void, Never>?
    /// Set when no still could be decoded, so every later layout pass does not
    /// start another multi-second attempt at the same file.
    private var stillFailed = false
    /// Loaded into Finder's Get Info pane (see `preferredSize(for:)`).
    private var isInspector = false

    private let log = QLAllLog.preview(.video)

    override var nibName: NSNib.Name? { nil }

    // MARK: - View

    override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 960, height: 600))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.cgColor
        view = container
    }

    // MARK: - QLPreviewingController

    func preparePreviewOfFile(at url: URL) async throws {
        // The process is reused across files. Drop whatever the last one built.
        teardown()
        currentURL = url

        // Header-only probe + chapter list; throws for `.ts` TypeScript and for
        // anything FFmpeg cannot open, which hands the file back to the system.
        let header = try await ContactSheetLoader.prepare(url: url)
        guard !Task.isCancelled, currentURL == url else { return }

        let sheet = ContactSheetView(url: url, header: header)
        sheet.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(sheet)
        NSLayoutConstraint.activate([
            sheet.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            sheet.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            sheet.topAnchor.constraint(equalTo: view.topAnchor),
            sheet.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        self.sheet = sheet

        preferredContentSize = preferredSize(for: header)
        updateCompactMode()

        log.debug("prepared \(url.lastPathComponent, privacy: .public) — \(header.plan.slots.count) frames, chapters: \(header.plan.fromChapters)")
    }

    // MARK: - Lifecycle

    override func viewDidAppear() {
        super.viewDidAppear()
        // A controller Quick Look shows again without a new prepare call
        // resumes the frames it stopped decoding when it went away.
        updateCompactMode()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        // Quick Look caches controllers; stop decoding for a panel nobody sees.
        sheet?.cancel()
        stillTask?.cancel()
        stillTask = nil
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        updateCompactMode()
    }

    // MARK: - Size

    /// Finder's Get Info sizes a not-yet-loaded preview to a 128 pt placeholder
    /// and asks for the natural size once. The sheet's size (strip and header
    /// included) has another aspect than the still shown there, and the
    /// difference becomes black bars. A 400 pt Get Info window, Finder's
    /// widest, gives a 368 pt preview.
    private static let inlinePlaceholderHeight: CGFloat = 128
    private static let widestInspectorPreviewWidth: CGFloat = 368

    private func preferredSize(for header: ContactSheetLoader.Header) -> NSSize {
        let bounds = view.bounds
        guard bounds.width > 1, bounds.height <= Self.inlinePlaceholderHeight + 0.5,
              header.aspectRatio > 0 else {
            isInspector = false
            return ContactSheetView.preferredSize(for: header)
        }
        isInspector = true
        let width = max(bounds.width, Self.widestInspectorPreviewWidth)
        return NSSize(width: width, height: max(1, (width / header.aspectRatio).rounded()))
    }

    // MARK: - Compact mode

    private var isCompact: Bool {
        // The panel grows to the size asked for in `preferredSize(for:)`, so
        // the size thresholds below no longer see a Get Info pane.
        if isInspector { return true }
        let size = view.bounds.size
        guard size.width > 0, size.height > 0 else { return false }
        // The width limit is for hosts that squeeze a grid into a column. A
        // panel as wide as the size this sheet asked for is not one of them,
        // however narrow that is: a portrait clip with no strip asks for 421 pt
        // and must not be mistaken for a Finder column.
        let asked = preferredContentSize.width - 8
        let minWidth = asked > 0 ? min(Self.compactWidth, asked) : Self.compactWidth
        return size.width < minWidth || size.height < Self.compactHeight
    }

    private func updateCompactMode() {
        guard sheet != nil else { return }
        if isCompact {
            // A hidden grid would otherwise keep decoding a dozen frames next to
            // the one the still needs.
            sheet?.cancel()
            sheet?.isHidden = true
            showStillFrame()
        } else {
            stillTask?.cancel()
            stillTask = nil
            stillView?.isHidden = true
            sheet?.isHidden = false
            sheet?.resume()
        }
    }

    private func showStillFrame() {
        if let stillView, stillView.image != nil {
            stillView.isHidden = false
            return
        }
        guard stillTask == nil, !stillFailed, let url = currentURL else { return }

        if stillView == nil {
            let imageView = NSImageView()
            imageView.imageScaling = .scaleProportionallyUpOrDown
            imageView.imageAlignment = .alignCenter
            // Never let the picture's own size set the panel's minimum size.
            for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
                imageView.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: axis)
                imageView.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: axis)
            }
            imageView.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                imageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                imageView.topAnchor.constraint(equalTo: view.topAnchor),
                imageView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
            stillView = imageView
        }

        stillTask = Task { [weak self] in
            // The panel is born tiny and grows a beat later; do not decode a
            // frame for a size that is about to change.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self, self.isCompact else { return }
            let image = await Self.renderStill(url: url)
            guard !Task.isCancelled else { return }
            if image == nil { self.stillFailed = true }
            self.stillView?.image = image
            self.stillView?.isHidden = !self.isCompact
            self.stillTask = nil
        }
    }

    /// Same frame the Finder icon shows, at 1280 pt wide. `@concurrent`:
    /// without it this would run on the caller's executor — the main actor —
    /// and the FFmpeg seek-and-decode would freeze the panel.
    @concurrent
    private nonisolated static func renderStill(url: URL) async -> NSImage? {
        let scale: CGFloat = 2
        guard let plan = try? await VideoThumbnailRenderer().plan(
            url: url, maximumSize: CGSize(width: 1280, height: 720), scale: scale
        ) else { return nil }
        let px = CGSize(width: plan.contextSize.width * scale, height: plan.contextSize.height * scale)
        guard let context = CGContext(
            data: nil, width: Int(px.width), height: Int(px.height),
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.scaleBy(x: scale, y: scale)
        guard plan.draw(context), let cg = context.makeImage() else { return nil }
        return NSImage(cgImage: cg, size: plan.contextSize)
    }

    // MARK: - Teardown

    private func teardown() {
        sheet?.cancel()
        sheet?.removeFromSuperview()
        sheet = nil
        stillTask?.cancel()
        stillTask = nil
        stillView?.removeFromSuperview()
        stillView = nil
        stillFailed = false
        isInspector = false
    }
}
