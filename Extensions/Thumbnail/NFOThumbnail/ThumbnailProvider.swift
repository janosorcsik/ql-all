import QLAllKit

/// Draws the ASCII art itself into the Finder icon. This is the feature Unfold
/// cannot have: it renders previews in a WKWebView, and a web view cannot be
/// snapshotted inside the thumbnail extension's sandboxed, time-boxed XPC service.
final class ThumbnailProvider: ThumbnailHostProvider {
    override class var group: PreviewGroup { .nfo }
    override func makeRenderer() -> any ThumbnailRenderer { NFOThumbnailRenderer() }
}
