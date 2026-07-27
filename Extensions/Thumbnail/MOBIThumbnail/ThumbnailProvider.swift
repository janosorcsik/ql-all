import QLAllKit

/// Cover-art thumbnail for Mobipocket/AZW/AZW3/PRC books (§9.9). The EPUB
/// appex handles preview (it reuses XHTMLAttributedBuilder), but thumbnails
/// are their own extension point, so this gets its own tiny appex the same
/// way NFO and Video do.
final class ThumbnailProvider: ThumbnailHostProvider {
    override class var group: PreviewGroup { .epub }
    override func makeRenderer() -> any ThumbnailRenderer { MOBIThumbnailRenderer() }
}
