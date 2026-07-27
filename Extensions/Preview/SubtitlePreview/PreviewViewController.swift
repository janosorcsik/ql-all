import QLAllKit

/// The whole extension. Everything else lives in QLAllKit.
final class PreviewViewController: PreviewHostController {
    override class var group: PreviewGroup { .subtitle }
    override func makeRenderer() -> any PreviewRenderer { SubtitlePreviewRenderer() }
}
