import CoreGraphics
import Foundation
import QLAllKit

/// Video thumbnails: embedded cover art if there is any, otherwise a decoded frame.
///
/// The claimed types must not conform to `public.movie`, which the system's
/// private `.secure` extension always wins (docs/99 ISSUE-3).
public struct VideoThumbnailRenderer: ThumbnailRenderer {

    public init() {}

    /// ThumbnailsAgent kills extensions that overstay, taking every pending
    /// tile with them. A decode call itself is not cancellable.
    private static let budget: Duration = .seconds(5)
    private static let openBudget: Duration = .seconds(3)
    /// Kept back from the first rung so fallbacks get time when the first seek is slow.
    private static let fallbackReserve: Duration = .seconds(1)

    public func plan(url: URL, maximumSize: CGSize, scale: CGFloat) async throws -> ThumbnailPlan {
        let deadline = ContinuousClock.now + Self.budget
        let file = try MediaFile(url: url, openBudget: Self.openBudget)
        let info = file.info

        // Cover art has its own aspect ratio; size to the image, not the video.
        let maxPixels = Int((max(maximumSize.width, maximumSize.height) * scale).rounded(.up))
        if let cover = file.coverArt(maxPixels: maxPixels) {
            let size = ThumbnailGeometry.fit(
                aspectRatio: CGFloat(cover.width) / CGFloat(cover.height),
                in: maximumSize
            )
            return .picture(cover, size: size, gray: 0)
        }

        let maxWidth = Int((maximumSize.width * scale).rounded(.up))
        guard let frame = Self.extractFrame(using: file, duration: info.duration,
                                            maxWidth: maxWidth, deadline: deadline) else {
            throw QLAllError.malformed("no decodable video frame")
        }

        let aspect = Self.aspectRatio(for: info, fallback: frame)
        let size = ThumbnailGeometry.fit(aspectRatio: aspect, in: maximumSize)
        return .picture(frame, size: size, gray: 0)
    }

    // MARK: Frame extraction

    private static func extractFrame(using file: MediaFile, duration: Double,
                                     maxWidth: Int, deadline: ContinuousClock.Instant) -> CGImage? {
        frame(duration: duration, deadline: deadline) { position, deadline in
            file.picture(at: position, maxWidth: maxWidth, deadline: deadline)
        }
    }

    /// Fractions of the duration to retry when a rung only finds flat frames.
    static let darkRetries: [Double] = [0.25, 0.5]

    /// The seek ladder: representative time, then 5 s, then 0 s, each with an
    /// earlier deadline than the next. A flat result triggers `darkRetries`
    /// but is kept if nothing better turns up.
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

    /// Declared display aspect first: PAL DVD rips store 720×576 but show at 1024×576.
    static func aspectRatio(for info: VideoInfo, fallback image: CGImage) -> CGFloat {
        if info.displayAspectRatio > 0, info.displayAspectRatio.isFinite {
            return CGFloat(info.displayAspectRatio)
        }
        if info.width > 0, info.height > 0 {
            return CGFloat(info.width) / CGFloat(info.height)
        }
        return CGFloat(image.width) / CGFloat(max(image.height, 1))
    }
}
