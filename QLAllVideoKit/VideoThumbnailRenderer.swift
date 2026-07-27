import CoreGraphics
import Foundation
import ImageIO
import QLAllKit
import VidCore

/// Video thumbnails: embedded cover art if there is any, otherwise a decoded frame.
///
/// This is the headline feature. macOS 26 ships no thumbnail generator for MKV,
/// WebM, AVI, WMV or FLV, and third-party plugins do not either — Unfold and
/// Glance render with WKWebView, which cannot be snapshotted inside a thumbnail
/// extension, and VidPreview claimed `public.movie`, which the system's private
/// `.secure` extension always wins (docs/99 ISSUE-3).
public struct VideoThumbnailRenderer: ThumbnailRenderer {

    public init() {}

    public func plan(url: URL, maximumSize: CGSize, scale: CGFloat) async throws -> ThumbnailPlan {
        try TransportStreamGuard.check(url)

        let decoder = try MediaDecoder(url: url)
        defer { decoder.close() }

        let info = decoder.videoInfo

        // 1. Cover art. MKV rips very often carry a poster, and it is both the
        //    nicest thumbnail and by far the cheapest: no seeking, no decoding.
        //    It has its own aspect ratio, so size to the image and not the video.
        if let data = await decoder.extractCoverImage(),
           let cover = Self.decodeImage(data) {
            let size = ThumbnailGeometry.fit(
                aspectRatio: CGFloat(cover.width) / CGFloat(cover.height),
                in: maximumSize
            )
            return Self.imagePlan(cover, size: size)
        }

        // 2. A real frame.
        guard let frame = await Self.extractFrame(using: decoder, duration: info.duration) else {
            throw QLAllError.malformed("no decodable video frame")
        }

        let aspect = Self.aspectRatio(for: info, fallback: frame)
        let size = ThumbnailGeometry.fit(aspectRatio: aspect, in: maximumSize)
        return Self.imagePlan(frame, size: size)
    }

    // MARK: Frame extraction

    /// The seek ladder, straight from VidPreview: 10% in, then 5s, then the very
    /// start.
    ///
    /// 10% skips distributor idents and black leader, which is why a naive
    /// "grab frame zero" thumbnailer gives you a wall of black tiles. The 5s and
    /// 0s rungs exist for clips too short or too broken to seek.
    private static func extractFrame(using decoder: MediaDecoder, duration: Double) async -> CGImage? {
        let positions: [Double] = [duration * 0.1, 5.0, 0.0]

        for position in positions {
            // A seek past the end fails; skip rather than burn a rung on it.
            if position > 0, duration > 0, position >= duration { continue }
            if (try? await decoder.seek(to: max(0, position))) == nil { continue }

            if let image = await decodeNextVideoFrame(from: decoder) { return image }
        }
        return nil
    }

    /// Pulls packets until a video frame materialises.
    ///
    /// The 200-packet cap bounds the work: in an interleaved container a keyframe
    /// is normally a handful of packets away, and a file where it is not is a file
    /// we should give up on rather than stall Finder's icon grid.
    private static func decodeNextVideoFrame(from decoder: MediaDecoder) async -> CGImage? {
        var inspected = 0
        while inspected < 200 {
            guard let packet = await decoder.demuxNextPacket() else { return nil }
            inspected += 1
            guard packet.isVideo else { continue }

            for decoded in await decoder.decodePacket(packet) {
                if case .video(let frame) = decoded,
                   let image = AVSystemVideoRenderer.createCGImage(from: frame) {
                    return image
                }
            }
        }
        return nil
    }

    // MARK: Geometry

    /// Prefers the container's declared display aspect so anamorphic content is
    /// not squeezed: PAL DVD rips store 720×576 but must be shown at 1024×576.
    private static func aspectRatio(for info: VideoInfo, fallback image: CGImage) -> CGFloat {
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

    /// Cover art arrives as encoded bytes (usually JPEG or PNG). ImageIO decodes
    /// both without AppKit, which matters off the main thread.
    private static func decodeImage(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}
