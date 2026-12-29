import QLAllKit

/// Drawn natively: a web view cannot be snapshotted inside a thumbnail extension.
final class ThumbnailProvider: ThumbnailHostProvider {
    override class var group: PreviewGroup { .nfo }
    override func makeRenderer() -> any ThumbnailRenderer { NFOThumbnailRenderer() }
}
