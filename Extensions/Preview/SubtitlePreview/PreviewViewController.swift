import QLAllKit

final class PreviewViewController: PreviewHostController {
    override class var group: PreviewGroup { .subtitle }
    override func makeRenderer() -> any PreviewRenderer { SubtitlePreviewRenderer() }
}
