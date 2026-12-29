import AppKit
import CoreGraphics
import Foundation

// MARK: - Preview

@MainActor
public struct PreviewContent {
    public let view: NSView

    /// A hint to Quick Look, in points; `nil` means no opinion.
    public let preferredSize: CGSize?

    public init(view: NSView, preferredSize: CGSize? = nil) {
        self.view = view
        self.preferredSize = preferredSize
    }

    /// Shared by document-shaped groups so the panel does not resize while
    /// arrowing through a folder.
    public static let documentSize = CGSize(width: 900, height: 640)
}

/// Finder's Get Info pane: it sizes a not-yet-loaded preview to a 128 pt
/// placeholder and its widest window gives 368 pt, so groups with a thumbnail
/// show that instead.
public enum InspectorPane {
    public static let placeholderHeight: CGFloat = 128
    public static let widestWidth: CGFloat = 368

    public static func contains(_ bounds: CGRect) -> Bool {
        bounds.width > 1 && bounds.height <= placeholderHeight + 0.5
    }
}

/// One instance per preview request, so renderers may hold per-file state.
@MainActor
public protocol PreviewRenderer: AnyObject {
    init()

    /// Throwing makes Quick Look fall through to the next generator.
    func prepare(url: URL) async throws -> PreviewContent
}

/// `@concurrent` keeps the parse a child of the preview's task, so Quick
/// Look's cancellation reaches it, while keeping it off the main actor.
@concurrent
public func parseOffMain<T: Sendable>(_ parse: @Sendable () throws -> T) async throws -> T {
    try Task.checkCancellation()
    let result = try parse()
    try Task.checkCancellation()
    return result
}

/// `parseOffMain` for non-`Sendable` results built from scratch inside
/// `build`; `sending` has the compiler verify nothing is left shared.
@concurrent
public func buildOffMain<T>(_ build: @Sendable () throws -> sending T) async throws -> sending T {
    try Task.checkCancellation()
    let result = try build()
    try Task.checkCancellation()
    return result
}

/// For views owning something (a popover, a timer) that must stop the moment
/// a warm extension swaps in the next file's view.
@MainActor
public protocol PreviewReplaceable: AnyObject {
    func teardownForReplacement()
}

// MARK: - Thumbnail

/// All reading and layout happens before; `draw` runs on Quick Look's budget.
public struct ThumbnailPlan: Sendable {
    /// In points; the context handed to `draw` is already scaled.
    public let contextSize: CGSize

    /// Return `false` to fall back to the generic icon.
    public let draw: @Sendable (CGContext) -> Bool

    public init(contextSize: CGSize, draw: @escaping @Sendable (CGContext) -> Bool) {
        self.contextSize = contextSize
        self.draw = draw
    }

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

    /// Opaque fill first so transparent pictures don't composite onto the tile.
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

/// Runs off the main thread on a much tighter budget than a preview. No
/// WKWebView (offscreen snapshots are unreliable here) and no AppKit text
/// drawing (it wants a main-thread context): CoreText / CoreGraphics only.
public protocol ThumbnailRenderer: Sendable {
    init()

    /// The tight budget applies to `ThumbnailPlan.draw`, not to this call.
    func plan(url: URL, maximumSize: CGSize, scale: CGFloat) async throws -> ThumbnailPlan
}

// MARK: - Geometry helper

public enum ThumbnailGeometry {
    /// Largest box with the aspect ratio inside `maximumSize`, so Finder
    /// neither letterboxes nor stretches. Sides stay ≥ 1 pt for extreme ratios.
    public static func fit(aspectRatio: CGFloat, in maximumSize: CGSize) -> CGSize {
        guard aspectRatio > 0, aspectRatio.isFinite,
              maximumSize.width > 0, maximumSize.height > 0 else {
            return maximumSize
        }
        let boxAspect = maximumSize.width / maximumSize.height
        if aspectRatio > boxAspect {
            return CGSize(width: maximumSize.width,
                          height: max(1, (maximumSize.width / aspectRatio).rounded(.down)))
        } else {
            return CGSize(width: max(1, (maximumSize.height * aspectRatio).rounded(.down)),
                          height: maximumSize.height)
        }
    }
}
