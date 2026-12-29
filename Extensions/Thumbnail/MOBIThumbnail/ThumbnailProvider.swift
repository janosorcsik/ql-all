import QLAllKit

/// Mobipocket/AZW cover thumbnails; previews are handled by the EPUB appex.
final class ThumbnailProvider: ThumbnailHostProvider {
    override class var group: PreviewGroup { .epub }
    override func makeRenderer() -> any ThumbnailRenderer { MOBIThumbnailRenderer() }
}
