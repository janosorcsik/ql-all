import QLAllKit

final class PreviewViewController: PreviewHostController {
    override class var group: PreviewGroup { .markdown }

    override func makeRenderer() -> any PreviewRenderer {
        MarkdownPreviewRenderer()
    }
}
