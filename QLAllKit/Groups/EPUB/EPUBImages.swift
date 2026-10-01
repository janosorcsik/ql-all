import AppKit
import ImageIO

/// Book images for the reader: decoded once, downsampled to the size they are
/// shown at, and wrapped as text attachments.
///
/// Decoding with ImageIO rather than `NSImage(data:)` keeps a 6000 px page scan
/// from sitting in memory at full size to be drawn 640 pt wide, and applies
/// the EXIF orientation. Vector images (SVG) have no pixel size, so they fall
/// back to `NSImage`.
enum EPUBImages {
    /// The reading column minus its padding.
    static let maxWidth: CGFloat = 640
    static let maxHeight: CGFloat = 800
    /// Refuse to decode anything claiming more pixels than this: a few
    /// kilobytes of PNG can declare a bitmap of several gigabytes.
    private static let maxPixels = 100_000_000

    /// An attachment sized to fit `box`, or `nil` when the bytes are not an
    /// image this system can decode.
    static func attachment(for data: Data, isVector: Bool = false,
                           fitting box: CGSize = CGSize(width: maxWidth, height: maxHeight)) -> NSTextAttachment? {
        guard let (image, size) = decode(data, isVector: isVector, fitting: box) else { return nil }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(origin: .zero, size: size)
        return attachment
    }

    /// The cover, drawn with rounded corners and a hairline border, for the
    /// top of the first page.
    static func coverAttachment(for data: Data, border: NSColor) -> NSTextAttachment? {
        let box = CGSize(width: 260, height: 380)
        guard let (image, size) = decode(data, isVector: false, fitting: box) else { return nil }
        let rounded = NSImage(size: size, flipped: false) { rect in
            let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
            NSGraphicsContext.current?.saveGraphicsState()
            shape.addClip()
            image.draw(in: rect)
            NSGraphicsContext.current?.restoreGraphicsState()
            border.setStroke()
            shape.lineWidth = 1
            shape.stroke()
            return true
        }
        let attachment = NSTextAttachment()
        attachment.image = rounded
        attachment.bounds = CGRect(origin: .zero, size: size)
        return attachment
    }

    private static func decode(_ data: Data, isVector: Bool,
                               fitting box: CGSize) -> (NSImage, CGSize)? {
        if !isVector, let source = CGImageSourceCreateWithData(data as CFData, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           var width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
           var height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
           width > 0, height > 0, width * height <= maxPixels {
            // EXIF orientations 5...8 turn the picture on its side.
            if let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue,
               (5...8).contains(orientation) {
                swap(&width, &height)
            }
            let scale = min(1, box.width / CGFloat(width), box.height / CGFloat(height))
            let size = CGSize(width: max(1, (CGFloat(width) * scale).rounded()),
                              height: max(1, (CGFloat(height) * scale).rounded()))
            // Twice the point size, for Retina; never more than the original.
            let pixels = min(CGFloat(max(width, height)), max(size.width, size.height) * 2)
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return (NSImage(cgImage: cgImage, size: size), size)
            }
        }

        // Vector images, or anything ImageIO would not open.
        guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else {
            return nil
        }
        let scale = min(1, box.width / image.size.width, box.height / image.size.height)
        let size = CGSize(width: max(1, (image.size.width * scale).rounded()),
                          height: max(1, (image.size.height * scale).rounded()))
        image.size = size
        return (image, size)
    }
}

/// How the reader refers to a place inside the book: links in a chapter carry
/// this URL, and a click on one is mapped back to an archive path.
enum EPUBLink {
    static let scheme = "qlall-epub"

    static func url(path: String, fragment: String?) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "book"
        components.path = "/" + path
        components.fragment = fragment
        return components.url
    }

    static func target(of url: URL) -> (path: String, fragment: String?)? {
        guard url.scheme == scheme else { return nil }
        return (String(url.path.dropFirst()), url.fragment)
    }
}
