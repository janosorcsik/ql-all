import Foundation
import QLAllKit

final class PreviewViewController: PreviewHostController {
    override class var group: PreviewGroup { .nfo }
    override func makeRenderer() -> any PreviewRenderer { NFOPreviewRenderer() }
    override func makeInspectorThumbnailRenderer(for url: URL) -> (any ThumbnailRenderer)? {
        NFOThumbnailRenderer(showsWholeArt: true)
    }
}
