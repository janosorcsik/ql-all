import QLAllKit

/// Draws the ASCII art itself into the Finder icon. Drawn natively, because a
/// web view cannot be snapshotted inside the thumbnail extension's sandboxed,
/// time-boxed XPC service.
final class ThumbnailProvider: ThumbnailHostProvider {
    override class var group: PreviewGroup { .nfo }
    override func makeRenderer() -> any ThumbnailRenderer { NFOThumbnailRenderer() }
}
