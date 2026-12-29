import CoreGraphics
import Foundation

/// Decodes a contact sheet's frames progressively: the whole sheet takes a
/// second or two, each frame well under 200 ms.
public enum ContactSheetLoader {

    public struct Header: @unchecked Sendable {
        public let document: VideoDocument
        public let plan: ContactSheetPlan
        public let aspectRatio: CGFloat
        /// Immutable `CGImage`, handed over once — hence the unchecked conformance.
        public let coverArt: CGImage?
    }

    /// Off the main actor: header I/O can be slow on a network volume.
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

    /// `CGImage` is immutable and handed over once, so unchecked is sound.
    public struct Frame: @unchecked Sendable {
        public let index: Int
        public let image: CGImage
    }

    /// Yields frames in slot order; undecodable ones are skipped, not retried.
    /// `only` restricts the run to those slot indices (a resumed sheet).
    public static func frames(url: URL, plan: ContactSheetPlan, only: Set<Int>? = nil) -> AsyncStream<Frame> {
        AsyncStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                defer { continuation.finish() }
                guard let file = try? MediaFile(url: url) else { return }
                for (index, slot) in plan.slots.enumerated() {
                    if Task.isCancelled { return }
                    if let only, !only.contains(index) { continue }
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
