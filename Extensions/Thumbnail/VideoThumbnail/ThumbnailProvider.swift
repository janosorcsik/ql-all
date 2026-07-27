import QLAllKit
import QLAllVideoKit

/// Video thumbnail extension — the feature no other plugin on this machine has.
final class ThumbnailProvider: ThumbnailHostProvider {
    override class var group: PreviewGroup { .video }
    override func makeRenderer() -> any ThumbnailRenderer { VideoThumbnailRenderer() }
}
