import QLAllKit

final class PreviewViewController: PreviewHostController {
    override class var group: PreviewGroup { .archive }

    override func makeRenderer() -> any PreviewRenderer { ArchivePreviewRenderer() }
}
