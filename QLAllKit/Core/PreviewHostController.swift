import AppKit
import OSLog
import QuickLookUI

/// Base class for every preview extension. The view-controller flavour of the
/// Quick Look API, because only it can host scrolling native views.
@MainActor
open class PreviewHostController: NSViewController, QLPreviewingController {

    open class var group: PreviewGroup {
        fatalError("PreviewHostController subclass must override `group`")
    }

    open func makeRenderer() -> any PreviewRenderer {
        fatalError("PreviewHostController subclass must override `makeRenderer()`")
    }

    /// Shown instead of the preview in Get Info.
    open func makeInspectorThumbnailRenderer(for url: URL) -> (any ThumbnailRenderer)? { nil }

    private var log: Logger { QLAllLog.preview(Self.group) }
    private var content: NSView?

    open override func loadView() {
        let root = NSView(frame: CGRect(origin: .zero, size: PreviewContent.documentSize))
        root.autoresizingMask = [.width, .height]
        view = root
    }

    /// Thrown errors are never shown; Quick Look just moves on, so log first.
    open func preparePreviewOfFile(at url: URL) async throws {
        let started = ContinuousClock.now
        log.debug("preparing \(url.lastPathComponent, privacy: .public)")

        if await installInspectorThumbnail(for: url) { return }

        let renderer = makeRenderer()
        do {
            let result = try await renderer.prepare(url: url)

            // The panel may be gone; a view installed now would never be torn down.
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
            guard Self.group.explainsFailures, !Task.isCancelled else { throw error }
            // Same size as a success, so the window doesn't shrink.
            install(PreviewProblemView(group: Self.group, error: error))
            preferredContentSize = PreviewContent.documentSize
        }
    }

    /// On `false` the normal preview takes over.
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

    private func install(_ child: NSView) {
        // A warm process reuses the view before the old one's window changes.
        (content as? PreviewReplaceable)?.teardownForReplacement()
        content?.removeFromSuperview()
        content = child
        child.pinEdges(to: view)
    }
}

extension Duration {
    var milliseconds: Int {
        let (seconds, attoseconds) = components
        return Int(seconds) * 1000 + Int(attoseconds / 1_000_000_000_000_000)
    }
}
