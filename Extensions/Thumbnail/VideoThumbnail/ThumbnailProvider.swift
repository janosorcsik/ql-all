import QLAllKit
import QLAllVideoKit

final class ThumbnailProvider: ThumbnailHostProvider {
    override class var group: PreviewGroup { .video }
    override func makeRenderer() -> any ThumbnailRenderer { VideoThumbnailRenderer() }
}
