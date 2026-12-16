import CoreGraphics
import Foundation

/// Renders the ASCII art itself as the Finder icon, drawn as an image rather
/// than a generic document glyph.
public struct NFOThumbnailRenderer: ThumbnailRenderer {

    /// Get Info shows the whole poster; Finder icons show its top at a legible
    /// size, in a portrait tile like the classic QuickNFO one (490 x 800).
    private let showsWholeArt: Bool

    public init() {
        showsWholeArt = false
    }

    public init(showsWholeArt: Bool) {
        self.showsWholeArt = showsWholeArt
    }

    public func plan(url: URL, maximumSize: CGSize, scale: CGFloat) async throws -> ThumbnailPlan {
        let document = try NFODocument(url: url)
        guard !document.lines.isEmpty else { throw QLAllError.empty }

        let theme = Theme.asciiArt
        // Scaled to the tile: a fixed 4pt border is invisible at 512pt and
        // eats half the canvas at 32pt.
        let inset = (min(maximumSize.width, maximumSize.height) * 0.03).rounded()
        var tile = maximumSize
        if !showsWholeArt {
            tile.width = min(maximumSize.width, (maximumSize.height * 490 / 800).rounded())
        }
        let size = ThumbnailCanvas.fittingSize(
            columns: document.columns,
            rows: document.lines.count,
            in: tile,
            theme: theme,
            inset: inset,
            showsWholeHeight: showsWholeArt
        )
        // Lay out and rasterise once, here. The draw block must only paint.
        let layout = ThumbnailCanvas.layoutMonospace(
            lines: document.lines,
            in: size,
            theme: theme,
            inset: inset,
            scale: scale,
            showsWholeHeight: showsWholeArt
        )

        return ThumbnailPlan(contextSize: size) { context in
            ThumbnailCanvas.fillBackground(context, size: size, theme: theme)
            ThumbnailCanvas.drawMonospace(layout, in: context, size: size, inset: inset)
            return true
        }
    }
}
