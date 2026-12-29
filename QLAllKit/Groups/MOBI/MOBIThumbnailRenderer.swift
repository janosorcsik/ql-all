import CoreGraphics
import Foundation
import ImageIO

/// Apple's iBooks thumbnailer doesn't claim mobipocket, so this one draws Finder's icons.
/// Coverless books throw so Quick Look falls back to the generic icon, not a blank tile.
public struct MOBIThumbnailRenderer: ThumbnailRenderer {

    public init() {}

    public func plan(url: URL, maximumSize: CGSize, scale: CGFloat) async throws -> ThumbnailPlan {
        let document = try MOBIDocument(url: url, includeText: false)
        return try Self.plan(coverData: document.coverImage, maximumSize: maximumSize, scale: scale)
    }

    /// Shared with `EPUBCoverThumbnailRenderer`.
    static func plan(coverData: Data?, maximumSize: CGSize, scale: CGFloat) throws -> ThumbnailPlan {
        // Decoded at tile size: covers are often thousands of pixels tall.
        let maxPixels = Int((max(maximumSize.width, maximumSize.height) * scale).rounded(.up))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(maxPixels, 1),
        ]
        guard let data = coverData,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cover = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else {
            throw QLAllError.unsupported("no cover image")
        }

        let size = ThumbnailGeometry.fit(
            aspectRatio: CGFloat(cover.width) / CGFloat(cover.height),
            in: maximumSize
        )
        return .picture(cover, size: size, gray: 1)
    }
}
