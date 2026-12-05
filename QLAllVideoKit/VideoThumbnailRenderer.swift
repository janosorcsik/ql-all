import CoreGraphics
import Foundation
import QLAllKit

/// Video thumbnails: embedded cover art if there is any, otherwise a decoded frame.
///
/// This is the headline feature. macOS 26 ships no thumbnail generator for MKV,
/// WebM, AVI, WMV or FLV. Two things make one possible here: frames are decoded
/// natively (a WKWebView cannot be snapshotted inside a thumbnail extension),
/// and the claimed types do not conform to `public.movie`, which the system's
/// private `.secure` extension always wins (docs/99 ISSUE-3).
public struct VideoThumbnailRenderer: ThumbnailRenderer {

    public init() {}

    /// Wall-clock budget for one thumbnail, opening the container included.
    /// ThumbnailsAgent kills extensions that overstay, and one stuck video
    /// takes every other pending tile down with it. Checked cooperatively
    /// between packets and inside blocking reads — a decode call itself is
    /// not cancellable.
    private static let budget: Duration = .seconds(5)
    /// The part of `budget` opening may use; the rest is left for decoding.
    private static let openBudget: Duration = .seconds(3)
    /// Held back from the first rung of the seek ladder. The fallback rungs
    /// exist for files where the first seek is the slow part (a Matroska
    /// without cues, a partial download); sharing one deadline, they got no
    /// time in exactly that case.
    private static let fallbackReserve: Duration = .seconds(1)

    public func plan(url: URL, maximumSize: CGSize, scale: CGFloat) async throws -> ThumbnailPlan {
        let deadline = ContinuousClock.now + Self.budget
        let file = try MediaFile(url: url, openBudget: Self.openBudget)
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

    private static func extractFrame(using file: MediaFile, duration: Double,
                                     maxWidth: Int, deadline: ContinuousClock.Instant) -> CGImage? {
        frame(duration: duration, deadline: deadline) { position, deadline in
            file.picture(at: position, maxWidth: maxWidth, deadline: deadline)
        }
    }

    /// Where in the file to look again when the representative frame and the
    /// keyframes after it are all flat: a long fade-in, a studio card, a
    /// black lead-in.
    static let darkRetries: [Double] = [0.25, 0.5]

    /// The seek ladder: the representative time, then 5 s, then the very start.
    /// The 5 s and 0 s rungs exist for clips too short or too broken to seek.
    /// Each rung stops a little earlier than the next, so a slow one cannot
    /// spend the time of those after it.
    ///
    /// A rung that decodes only a flat picture sends the search to
    /// `darkRetries` instead; the flat picture is kept in case nothing better
    /// turns up, as it is still a frame of this video.
    static func frame<Picture>(
        duration: Double, deadline: ContinuousClock.Instant,
        decode: (_ position: Double, _ deadline: ContinuousClock.Instant) -> (image: Picture, isBlank: Bool)?
    ) -> Picture? {
        let rungs: [(position: Double, deadline: ContinuousClock.Instant)] = [
            (RepresentativeFrame.time(duration: duration), deadline - fallbackReserve),
            (5.0, deadline - fallbackReserve / 2),
            (0.0, deadline),
        ]
        for rung in rungs {
            // A seek past the end fails; skip rather than burn a rung on it.
            if rung.position > 0, duration > 0, rung.position >= duration { continue }
            guard let found = decode(rung.position, rung.deadline) else { continue }
            guard found.isBlank, duration > 0 else { return found.image }

            for fraction in darkRetries {
                let position = duration * fraction
                // The same keyframe again would be the same flat picture.
                guard abs(position - rung.position) >= 1 else { continue }
                if let retry = decode(position, deadline - fallbackReserve / 2), !retry.isBlank {
                    return retry.image
                }
            }
            return found.image
        }
        return nil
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
