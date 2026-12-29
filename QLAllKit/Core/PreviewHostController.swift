import AppKit
import OSLog
import QuickLookUI

/// Base class for every preview extension, so each `.appex` is a shim that
/// names its group and renderer. The view-controller flavour of the Quick
/// Look API, because only it can host scrolling native views.
@MainActor
open class PreviewHostController: NSViewController, QLPreviewingController {

    // MARK: Subclass contract

    /// Which group this extension serves. Used for logging only.
    open class var group: PreviewGroup {
        fatalError("PreviewHostController subclass must override `group`")
    }

    /// Creates the renderer for this request. One renderer per file.
    open func makeRenderer() -> any PreviewRenderer {
        fatalError("PreviewHostController subclass must override `makeRenderer()`")
    }

    /// A thumbnail renderer for `url`, shown instead of the preview in Get Info.
    open func makeInspectorThumbnailRenderer(for url: URL) -> (any ThumbnailRenderer)? { nil }

    // MARK: Lifecycle

    private var log: Logger { QLAllLog.preview(Self.group) }
    private var content: NSView?

    open override func loadView() {
        let root = NSView(frame: CGRect(origin: .zero, size: PreviewContent.documentSize))
        root.autoresizingMask = [.width, .height]
        view = root
    }

    // MARK: QLPreviewingController

    /// Quick Look's entry point. Errors thrown here are not shown to the user —
    /// the system simply moves on to the next generator, so log before rethrowing.
    open func preparePreviewOfFile(at url: URL) async throws {
        let started = ContinuousClock.now
        log.debug("preparing \(url.lastPathComponent, privacy: .public)")

        if await installInspectorThumbnail(for: url) { return }

        let renderer = makeRenderer()
        do {
            let result = try await renderer.prepare(url: url)

            // Preparing is async and the panel can be gone by the time it
            // finishes; a view installed anyway would never be torn down.
            guard !Task.isCancelled else {
                (result.view as? PreviewReplaceable)?.teardownForReplacement()
                log.debug("discarded \(url.lastPathComponent, privacy: .public): cancelled")
                return
            }

            install(result.view)
            if let size = result.preferredSize {
                preferredContentSize = size
            }
            log.info("""
                rendered \(url.lastPathComponent, privacy: .public) \
                in \(started.duration(to: .now).milliseconds, privacy: .public) ms
                """)
        } catch {
            log.error("""
                failed \(url.lastPathComponent, privacy: .public): \
                \(error.localizedDescription, privacy: .public)
                """)
            // Where the system's fallback is only the generic icon, a sentence
            // about what went wrong is the better preview.
            guard Self.group.explainsFailures, !Task.isCancelled else { throw error }
            // Same room, different message: a file that fails should not open
            // a smaller window than one that succeeds.
            install(PreviewProblemView(group: Self.group, error: error))
            preferredContentSize = PreviewContent.documentSize
        }
    }

    // MARK: Get Info

    /// Shows the thumbnail instead of the preview when loaded into Get Info.
    /// Returns whether it did; on `false` the normal preview takes over.
    private func installInspectorThumbnail(for url: URL) async -> Bool {
        guard InspectorPane.contains(view.bounds),
              let renderer = makeInspectorThumbnailRenderer(for: url) else { return false }

        let width = max(view.bounds.width, InspectorPane.widestWidth)
        let scale: CGFloat = 2
        guard let plan = try? await renderer.plan(
            url: url, maximumSize: CGSize(width: width, height: width), scale: scale
        ), !Task.isCancelled, let image = plan.image(scale: scale) else { return false }

        install(NSImageView.filling(image))
        preferredContentSize = plan.contextSize
        log.debug("inspector thumbnail for \(url.lastPathComponent, privacy: .public)")
        return true
    }

    // MARK: Helpers

    /// Pins `child` edge to edge inside the root view, replacing anything before it.
    private func install(_ child: NSView) {
        // A warm process reuses the view before the old one's window changes.
        (content as? PreviewReplaceable)?.teardownForReplacement()
        content?.removeFromSuperview()
        content = child
        child.pinEdges(to: view)
    }
}

// MARK: -

extension Duration {
    /// Milliseconds, rounded, for log messages.
    var milliseconds: Int {
        let (seconds, attoseconds) = components
        return Int(seconds) * 1000 + Int(attoseconds / 1_000_000_000_000_000)
    }
}
