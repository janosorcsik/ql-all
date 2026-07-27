import QLAllKit

/// Markdown preview shim. Every line of behaviour lives in QLAllKit.
final class PreviewViewController: PreviewHostController {
    override class var group: PreviewGroup { .markdown }

    override func makeRenderer() -> any PreviewRenderer {
        MarkdownPreviewRenderer()
    }
}
