import AppKit
import QLAllKit
import QLAllVideoKit
import Quartz

/// Video preview: a contact sheet, not a player. Not a `PreviewHostController`
/// because the tiles fill in after the view is on screen.
final class PreviewViewController: NSViewController, QLPreviewingController {

    private var sheet: ContactSheetView?
    private var currentURL: URL?

    /// Below these, show a single still instead of the grid: Finder's column
    /// view (max 560 pt wide) and Get Info (128 pt high) also host previews.
    private static let compactWidth: CGFloat = 600
    private static let compactHeight: CGFloat = 160
    private var stillView: NSImageView?
    private var stillTask: Task<Void, Never>?
    /// Stops every layout pass from retrying a multi-second failed decode.
    private var stillFailed = false
    private var isInspector = false

    private let log = QLAllLog.preview(.video)

    override var nibName: NSNib.Name? { nil }

    override func loadView() {
        let container = NSView(frame: NSRect(origin: .zero, size: PreviewContent.documentSize))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.cgColor
        view = container
    }

    func preparePreviewOfFile(at url: URL) async throws {
        // The process is reused across files.
        teardown()
        currentURL = url

        // Throwing hands the file back to the system (e.g. `.ts` TypeScript).
        let header = try await ContactSheetLoader.prepare(url: url)
        guard !Task.isCancelled, currentURL == url else { return }

        let sheet = ContactSheetView(url: url, header: header)
        sheet.pinEdges(to: view)
        self.sheet = sheet

        preferredContentSize = preferredSize(for: header)
        updateCompactMode()

        log.debug("prepared \(url.lastPathComponent, privacy: .public) — \(header.plan.slots.count) frames, chapters: \(header.plan.fromChapters)")
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        // Quick Look may reshow a cached controller without a new prepare call.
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

    /// In Get Info, the still's own aspect, so it gets no black bars.
    private func preferredSize(for header: ContactSheetLoader.Header) -> NSSize {
        let bounds = view.bounds
        guard InspectorPane.contains(bounds), header.aspectRatio > 0 else {
            isInspector = false
            return ContactSheetView.preferredSize(for: header)
        }
        isInspector = true
        let width = max(bounds.width, InspectorPane.widestWidth)
        return NSSize(width: width, height: max(1, (width / header.aspectRatio).rounded()))
    }

    private var isCompact: Bool {
        // The pane grows to `preferredSize(for:)`, so the thresholds no longer see Get Info.
        if isInspector { return true }
        let size = view.bounds.size
        guard size.width > 0, size.height > 0 else { return false }
        // A panel as wide as we asked for (a narrow portrait clip, say) is not a
        // Finder column; a little slack absorbs the panel's rounding.
        let asked = preferredContentSize.width - Design.Space.xs
        let minWidth = asked > 0 ? min(Self.compactWidth, asked) : Self.compactWidth
        return size.width < minWidth || size.height < Self.compactHeight
    }

    private func updateCompactMode() {
        guard sheet != nil else { return }
        if isCompact {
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
            let imageView = NSImageView.filling(nil)
            imageView.pinEdges(to: view)
            stillView = imageView
        }

        stillTask = Task { [weak self] in
            // The panel is born tiny and grows a beat later.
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

    /// Same frame the Finder icon shows, as large as the sheet's stage.
    @concurrent
    private nonisolated static func renderStill(url: URL) async -> NSImage? {
        let scale: CGFloat = 2
        return try? await VideoThumbnailRenderer().plan(
            url: url, maximumSize: ContactSheetView.largestStage, scale: scale
        ).image(scale: scale)
    }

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
