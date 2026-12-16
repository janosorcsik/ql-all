import Foundation
import QLAllKit

/// The entire extension. Everything else lives in QLAllKit so that adding a group
/// is a new Info.plist plus this four-line shim.
final class PreviewViewController: PreviewHostController {
    override class var group: PreviewGroup { .nfo }
    override func makeRenderer() -> any PreviewRenderer { NFOPreviewRenderer() }
    override func makeInspectorThumbnailRenderer(for url: URL) -> (any ThumbnailRenderer)? {
        NFOThumbnailRenderer(showsWholeArt: true)
    }
}
