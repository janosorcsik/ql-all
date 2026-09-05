import CoreGraphics
import Foundation
import QLAllKit

/// Video thumbnails: embedded cover art if there is any, otherwise a decoded frame.
///
/// This is the headline feature. macOS 26 ships no thumbnail generator for MKV,
/// WebM, AVI, WMV or FLV, and third-party plugins do not either — Unfold and
/// Glance render with WKWebView, which cannot be snapshotted inside a thumbnail
/// extension, and VidPreview claimed `public.movie`, which the system's private
/// `.secure` extension always wins (docs/99 ISSUE-3).
public struct VideoThumbnailRenderer: ThumbnailRenderer {

    public init() {}

    /// Wall-clock budget for the whole seek/decode ladder. ThumbnailsAgent kills
    /// extensions that overstay, and one stuck video takes every other pending
    /// tile down with it. Checked cooperatively between packets — the decoder
    /// itself is not cancellable.
    private static let budget: Duration = .seconds(3)

    public func plan(url: URL, maximumSize: CGSize, scale: CGFloat) async throws -> ThumbnailPlan {
        let file = try MediaFile(url: url)
        let info = file.info

        // 1. Cover art. MKV rips very often carry a poster, and it is both the
        //    nicest thumbnail and by far the cheapest: no seeking, no decoding.
        //    It has its own aspect ratio, so size to the image and not the video.
        let maxPixels = Int((max(maximumSize.width, maximumSize.height) * scale).rounded(.up))
        if let cover = file.coverArt(maxPixels: maxPixels) {
            let size = ThumbnailGeometry.fit(
                aspectRatio: CGFloat(cover.width) / CGFloat(cover.height),
                in: maximumSize
            )
            return Self.imagePlan(cover, size: size)
        }

        // 2. A real frame.
        let deadline = ContinuousClock.now + Self.budget
        // Decode no wider than the tile needs in device pixels.
        let maxWidth = Int((maximumSize.width * scale).rounded(.up))
        guard let frame = Self.extractFrame(using: file, duration: info.duration,
                                            maxWidth: maxWidth, deadline: deadline) else {
            throw QLAllError.malformed("no decodable video frame")
        }

        let aspect = Self.aspectRatio(for: info, fallback: frame)
        let size = ThumbnailGeometry.fit(aspectRatio: aspect, in: maximumSize)
        return Self.imagePlan(frame, size: size)
    }

    // MARK: Frame extraction

    /// The seek ladder: the representative time, then 5 s, then the very start.
    /// The 5 s and 0 s rungs exist for clips too short or too broken to seek.
    private static func extractFrame(using file: MediaFile, duration: Double,
                                     maxWidth: Int, deadline: ContinuousClock.Instant) -> CGImage? {
        let positions: [Double] = [snapshotTime(duration: duration), 5.0, 0.0]
        for position in positions {
            // A seek past the end fails; skip rather than burn a rung on it.
            if position > 0, duration > 0, position >= duration { continue }
            if let image = file.frame(at: position, maxWidth: maxWidth, deadline: deadline) { return image }
        }
        return nil
    }

    /// Where the representative frame is taken from.
    ///
    /// Two heuristics, blended. VidPreview used 10% in: past idents, past a
    /// series' cold open and title card, into the episode proper. QuickLookVideo
    /// used a flat 60 s: for a two-hour film, 10% is twelve minutes in — deep
    /// enough to spoil, and a long seek on a slow volume. So: 10%, but never
    /// past 90 s; and clips too short for any of that get their midpoint, since
    /// frame 0 of a short clip is almost always black or a fade-in.
    static func snapshotTime(duration: Double) -> Double {
        guard duration.isFinite, duration > 0 else { return 0 }
        if duration < 10 { return duration / 2 }
        return min(duration * 0.1, 90)
    }

    // MARK: Geometry

    /// Prefers the container's declared display aspect so anamorphic content is
    /// not squeezed: PAL DVD rips store 720×576 but must be shown at 1024×576.
    static func aspectRatio(for info: VideoInfo, fallback image: CGImage) -> CGFloat {
        if info.displayAspectRatio > 0, info.displayAspectRatio.isFinite {
            return CGFloat(info.displayAspectRatio)
        }
        if info.width > 0, info.height > 0 {
            return CGFloat(info.width) / CGFloat(info.height)
        }
        return CGFloat(image.width) / CGFloat(max(image.height, 1))
    }

    // MARK: Painting

    /// Wraps the decoded image in a plan.
    ///
    /// `SendableImage` exists because `ThumbnailPlan.draw` is `@Sendable` and has
    /// to capture the bitmap. A `CGImage` handed over here is immutable and never
    /// touched again, so the unchecked conformance is sound.
    private static func imagePlan(_ image: CGImage, size: CGSize) -> ThumbnailPlan {
        let box = SendableImage(image)
        return ThumbnailPlan(contextSize: size) { context in
            // Fill first: transparent source images (a PNG poster with rounded
            // corners) would otherwise composite onto whatever the tile contains.
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(CGRect(origin: .zero, size: size))
            context.interpolationQuality = .high
            context.draw(box.image, in: CGRect(origin: .zero, size: size))
            return true
        }
    }

    private struct SendableImage: @unchecked Sendable {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }
}
