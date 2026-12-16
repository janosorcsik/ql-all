import CoreGraphics
import Foundation

/// The EPUB's cover as a picture. Finder's icons come from Apple's generator,
/// so this is used only where the preview pane has to show one picture: Get Info.
public struct EPUBCoverThumbnailRenderer: ThumbnailRenderer {

    public init() {}

    public func plan(url: URL, maximumSize: CGSize, scale: CGFloat) async throws -> ThumbnailPlan {
        let document = try EPUBDocument(url: url)
        return try MOBIThumbnailRenderer.plan(
            coverData: document.coverImage, maximumSize: maximumSize, scale: scale
        )
    }
}
