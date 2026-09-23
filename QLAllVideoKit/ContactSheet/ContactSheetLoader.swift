import CoreGraphics
import Foundation

/// Decodes a contact sheet's frames one after another and hands each to the
/// view as it lands.
///
/// Progressive on purpose: a dozen 1080p seek-and-decodes take one to two
/// seconds in total, which is far too long to keep the panel blank, but each
/// individual frame arrives in well under 200 ms. One `MediaFile` (one
/// decoder) is reused for the whole run; the view's `Task` cancels it when the
/// panel goes away.
public enum ContactSheetLoader {

    public struct Header: @unchecked Sendable {
        public let document: VideoDocument
        public let plan: ContactSheetPlan
        public let aspectRatio: CGFloat
        /// Embedded poster, shown first in the strip when present. Immutable
        /// `CGImage`, handed over once — hence the unchecked conformance.
        public let coverArt: CGImage?
    }

    /// Probes the container and decides the frames. Header only, but still
    /// file I/O that can be slow on a network volume, so it runs off the main
    /// actor and stays cancellable.
    @concurrent
    public static func prepare(url: URL) async throws -> Header {
        try Task.checkCancellation()
        let (document, file) = try VideoDocument.metadata(for: url)
        let plan = ContactSheetPlan.make(duration: document.duration, chapters: file.info.chapters)
        let aspect: CGFloat
        if document.displayAspectRatio > 0, document.displayAspectRatio.isFinite {
            aspect = CGFloat(document.displayAspectRatio)
        } else if document.width > 0, document.height > 0 {
            aspect = CGFloat(document.width) / CGFloat(document.height)
        } else {
            aspect = 16.0 / 9.0
        }
        return Header(document: document, plan: plan, aspectRatio: aspect,
                      coverArt: file.coverArt(maxPixels: 1600))
    }

    /// A decoded frame for one slot. `CGImage` is immutable and handed over
    /// exactly once, so the unchecked conformance is sound.
    public struct Frame: @unchecked Sendable {
        public let index: Int
        public let image: CGImage
    }

    /// Yields frames as they decode, in slot order. Frames that cannot be
    /// decoded are skipped, not retried: a hole is better than a stall.
    /// `only` restricts the run to those slot indices (a resumed sheet).
    public static func frames(url: URL, plan: ContactSheetPlan, only: Set<Int>? = nil) -> AsyncStream<Frame> {
        AsyncStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                defer { continuation.finish() }
                guard let file = try? MediaFile(url: url) else { return }
                for (index, slot) in plan.slots.enumerated() {
                    if Task.isCancelled { return }
                    if let only, !only.contains(index) { continue }
                    // Per-frame budget; the whole sheet is bounded by count × this.
                    let deadline = ContinuousClock.now + .seconds(2)
                    // Tiles top out around 320 pt wide; 640 px covers Retina.
                    if let image = file.frame(at: slot.time, maxWidth: 640, deadline: deadline) {
                        continuation.yield(Frame(index: index, image: image))
                    }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
