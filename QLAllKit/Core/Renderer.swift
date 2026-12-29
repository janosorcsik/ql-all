import AppKit
import CoreGraphics
import Foundation

// MARK: - Preview

/// What a preview renderer hands back to the host controller.
@MainActor
public struct PreviewContent {
    /// The view to install, pinned edge to edge in the Quick Look panel.
    public let view: NSView

    /// Ideal size in points. Quick Look treats this as a hint, not a demand.
    /// `nil` means "no opinion".
    public let preferredSize: CGSize?

    public init(view: NSView, preferredSize: CGSize? = nil) {
        self.view = view
        self.preferredSize = preferredSize
    }

    /// The one size every document-shaped group asks for, so the panel does
    /// not resize while arrowing through a folder. Content with a natural size
    /// (an NFO's art, a video's frame) still sizes to fit.
    public static let documentSize = CGSize(width: 900, height: 640)
}

/// Finder's Get Info pane. It sizes a not-yet-loaded preview to a 128 pt
/// placeholder and asks for the natural size once; its widest window gives a
/// 368 pt preview. There is no room to read, so groups with a thumbnail show
/// that instead.
public enum InspectorPane {
    public static let placeholderHeight: CGFloat = 128
    public static let widestWidth: CGFloat = 368

    /// Whether a root view of `bounds` is that placeholder.
    public static func contains(_ bounds: CGRect) -> Bool {
        bounds.width > 1 && bounds.height <= placeholderHeight + 0.5
    }
}

/// Renders a file into an AppKit view for the Quick Look panel.
///
/// One instance per preview request; the host controller creates it, uses it
/// once, and drops it. Renderers may therefore hold per-file state.
@MainActor
public protocol PreviewRenderer: AnyObject {
    init()

    /// Parse `url` and build the view. Throwing makes Quick Look fall through to
    /// the next candidate generator, which is exactly what we want for files we
    /// were offered but cannot actually handle.
    func prepare(url: URL) async throws -> PreviewContent
}

/// Runs a synchronous parse off the main actor.
///
/// `prepare(url:)` is main-actor isolated, so a document built directly in it
/// blocks the panel for as long as the parse takes, and Quick Look's
/// cancellation cannot reach it. `@concurrent` keeps this a child of the
/// preview's task — cancelling the request cancels the parse — while moving
/// the work onto the global executor. Only view construction should remain on
/// the main actor.
@concurrent
public func parseOffMain<T: Sendable>(_ parse: @Sendable () throws -> T) async throws -> T {
    try Task.checkCancellation()
    let result = try parse()
    try Task.checkCancellation()
    return result
}

/// `parseOffMain` for a result that is not `Sendable` — an attributed string,
/// a text attachment — but is made from scratch inside `build` and handed
/// over whole. `sending` has the compiler check exactly that: nothing the
/// result refers to may stay behind on the thread that built it.
@concurrent
public func buildOffMain<T>(_ build: @Sendable () throws -> sending T) async throws -> sending T {
    try Task.checkCancellation()
    let result = try build()
    try Task.checkCancellation()
    return result
}

/// Conform when a preview view owns something that must go the instant it
/// stops being the active preview (an open popover, a timer) rather than
/// whenever its window notices. A warm extension process swaps in the next
/// file's view directly.
@MainActor
public protocol PreviewReplaceable: AnyObject {
    /// Stop immediately: this view is being replaced or discarded right now.
    func teardownForReplacement()
}

// MARK: - Thumbnail

/// A fully prepared thumbnail: the canvas size plus a closure that paints it.
/// All reading and layout happens before; `draw` runs on Quick Look's budget.
public struct ThumbnailPlan: Sendable {
    /// Canvas size in **points**. The context handed to `draw` is already scaled,
    /// so draw in these coordinates and ignore the device scale.
    public let contextSize: CGSize

    /// Paints the thumbnail. Return `false` to tell Quick Look the render failed
    /// and it should fall back to the generic icon.
    public let draw: @Sendable (CGContext) -> Bool

    public init(contextSize: CGSize, draw: @escaping @Sendable (CGContext) -> Bool) {
        self.contextSize = contextSize
        self.draw = draw
    }

    /// Paints the plan into a bitmap, for showing a thumbnail inside a preview.
    public func image(scale: CGFloat) -> NSImage? {
        guard let context = CGContext(
            data: nil,
            width: Int(contextSize.width * scale), height: Int(contextSize.height * scale),
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.scaleBy(x: scale, y: scale)
        guard draw(context), let image = context.makeImage() else { return nil }
        return NSImage(cgImage: image, size: contextSize)
    }

    /// A plan that paints `image` edge to edge over an opaque `gray` fill, so
    /// transparent pictures never composite onto whatever the tile held.
    public static func picture(_ image: CGImage, size: CGSize, gray: CGFloat) -> ThumbnailPlan {
        let box = SendableImage(image: image)
        return ThumbnailPlan(contextSize: size) { context in
            context.setFillColor(gray: gray, alpha: 1)
            context.fill(CGRect(origin: .zero, size: size))
            context.interpolationQuality = .high
            context.draw(box.image, in: CGRect(origin: .zero, size: size))
            return true
        }
    }

    /// An immutable `CGImage` handed to `draw` and never touched again.
    private struct SendableImage: @unchecked Sendable {
        let image: CGImage
    }
}

/// Renders a file into a bitmap for Finder icons and Gallery view.
///
/// This runs inside a sandboxed extension process driven by
/// `com.apple.quicklook.ThumbnailsAgent`, with a **much** tighter
/// time budget than a preview, and off the main thread. Two hard rules follow:
///
/// 1. **No WKWebView.** Offscreen web snapshots are unreliable here. Native
///    CoreText / CoreGraphics only.
/// 2. **No AppKit text layout.** Use CoreText (`CTFontCreateWithName`,
///    `CTLineDraw`) rather than `NSFont` / `NSAttributedString` drawing, which
///    wants a main-thread graphics context.
public protocol ThumbnailRenderer: Sendable {
    init()

    /// Read and lay out `url`, returning a plan sized to fit `maximumSize`.
    ///
    /// `async` so a renderer may await I/O or decoding; a thumbnail is allowed
    /// to take its time *here* — the tight budget applies to `ThumbnailPlan.draw`,
    /// not to this call.
    ///
    /// - Parameters:
    ///   - maximumSize: Upper bound in points, from `QLFileThumbnailRequest`.
    ///   - scale: Device scale factor, for choosing e.g. hairline widths.
    func plan(url: URL, maximumSize: CGSize, scale: CGFloat) async throws -> ThumbnailPlan
}

// MARK: - Geometry helper

public enum ThumbnailGeometry {
    /// Largest box with the given aspect ratio that fits inside `maximumSize`.
    ///
    /// Quick Look gives a maximum, not a target. Returning a correctly
    /// proportioned smaller box is what makes Finder render the thumbnail
    /// without letterboxing or stretching it.
    ///
    /// Neither side goes below one point: the ratio comes from a file, and a
    /// 1 × 10000 picture would otherwise round to a zero-width canvas.
    public static func fit(aspectRatio: CGFloat, in maximumSize: CGSize) -> CGSize {
        guard aspectRatio > 0, aspectRatio.isFinite,
              maximumSize.width > 0, maximumSize.height > 0 else {
            return maximumSize
        }
        let boxAspect = maximumSize.width / maximumSize.height
        if aspectRatio > boxAspect {
            // Wider than the box: width-bound.
            return CGSize(width: maximumSize.width,
                          height: max(1, (maximumSize.width / aspectRatio).rounded(.down)))
        } else {
            // Taller than the box: height-bound.
            return CGSize(width: max(1, (maximumSize.height * aspectRatio).rounded(.down)),
                          height: maximumSize.height)
        }
    }
}
