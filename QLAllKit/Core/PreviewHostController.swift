import AppKit
import OSLog
import QuickLookUI

/// Base class for every ql-all **preview** extension.
///
/// The whole point of this class is that each `.appex` is a four-line shim:
///
/// ```swift
/// import QLAllKit
///
/// final class PreviewViewController: PreviewHostController {
///     override class var group: PreviewGroup { .nfo }
///     override func makeRenderer() -> any PreviewRenderer { NFOPreviewRenderer() }
/// }
/// ```
///
/// All logic lives in `QLAllKit`; the extension bundles exist only to carry an
/// `Info.plist` full of UTIs. This is the one idea worth stealing from Unfold
/// (see docs/02-UNFOLD-REVERSE-ENGINEERING.md §10).
///
/// Note this is the **view-controller** flavour of the Quick Look preview API
/// (`QLIsDataBasedPreview = false`). The data-based flavour can only return
/// html / pdf / image / rtf / a drawing block, none of which give us a scrollable
/// native `NSTextView` or `NSOutlineView`.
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

    /// Fallback size used before the renderer has an opinion.
    open class var defaultSize: CGSize { PreviewContent.documentSize }

    // MARK: Lifecycle

    private var log: Logger { QLAllLog.preview(Self.group) }
    private var content: NSView?

    open override func loadView() {
        let root = NSView(frame: CGRect(origin: .zero, size: Self.defaultSize))
        root.autoresizingMask = [.width, .height]
        view = root
    }

    // MARK: QLPreviewingController

    /// Quick Look's entry point. Errors thrown here are not shown to the user —
    /// the system simply moves on to the next generator, so log before rethrowing.
    open func preparePreviewOfFile(at url: URL) async throws {
        let started = ContinuousClock.now
        log.debug("preparing \(url.lastPathComponent, privacy: .public)")

        let renderer = makeRenderer()
        do {
            let result = try await renderer.prepare(url: url)

            // Preparing is async and the panel can be gone by the time it
            // finishes. Installing anyway would leave a live view — a playing
            // video, most visibly — parented into a controller nobody is
            // showing, with no window transition left to trigger its teardown.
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

    // MARK: Helpers

    /// Pins `child` edge to edge inside the root view, replacing anything before it.
    private func install(_ child: NSView) {
        // Stop the outgoing view *before* swapping it out. Relying on
        // `removeFromSuperview()` to trigger `viewDidMoveToWindow(nil)` is not
        // enough: this same extension process can be reused for the very next
        // preview before the old view's window ever changes, so a still-playing
        // video would otherwise keep running behind the new content. See
        // `PreviewReplaceable`.
        (content as? PreviewReplaceable)?.teardownForReplacement()
        content?.removeFromSuperview()
        content = child
        child.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            child.topAnchor.constraint(equalTo: view.topAnchor),
            child.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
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
