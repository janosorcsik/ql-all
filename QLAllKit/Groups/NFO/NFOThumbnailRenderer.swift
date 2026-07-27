import CoreGraphics
import Foundation

/// Renders the ASCII art itself as the Finder icon.
///
/// This is the explicit requirement for the NFO group: the thumbnail is the art,
/// drawn as an image — not a generic document glyph with a corner fold. It is also
/// the smoke test for the whole architecture, because it exercises the one thing
/// no existing plugin does: a real Quick Look thumbnail extension.
public struct NFOThumbnailRenderer: ThumbnailRenderer {

    private let theme = Theme.asciiArt

    public init() {}

    public func plan(url: URL, maximumSize: CGSize, scale: CGFloat) async throws -> ThumbnailPlan {
        let document = try NFODocument(url: url)
        guard !document.lines.isEmpty else { throw QLAllError.empty }

        let theme = self.theme
        let inset = Self.inset(for: maximumSize)
        let size = ThumbnailCanvas.fittingSize(
            columns: document.columns,
            rows: document.lines.count,
            in: maximumSize,
            theme: theme,
            inset: inset
        )
        // Lay out once, here, while we still have time. The draw block must only paint.
        let layout = ThumbnailCanvas.layoutMonospace(
            lines: document.lines,
            in: size,
            theme: theme,
            inset: inset
        )

        return ThumbnailPlan(contextSize: size) { context in
            ThumbnailCanvas.fillBackground(context, size: size, theme: theme)
            ThumbnailCanvas.drawMonospace(layout, in: context, size: size,
                                          theme: theme, inset: inset)
            return true
        }
    }

    // MARK: - Geometry

    /// Padding scaled to the tile: a fixed 4pt border is invisible at 512pt and
    /// eats half the canvas at 32pt.
    static func inset(for size: CGSize) -> CGFloat {
        (min(size.width, size.height) * 0.03).rounded()
    }

}
