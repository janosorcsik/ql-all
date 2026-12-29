import QLAllKit

final class PreviewViewController: PreviewHostController {
    override class var group: PreviewGroup { .torrent }

    override func makeRenderer() -> any PreviewRenderer { TorrentPreviewRenderer() }
}
