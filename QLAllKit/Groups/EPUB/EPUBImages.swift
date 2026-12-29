import AppKit
import ImageIO

/// Book images for the reader: decoded once, downsampled to the size they are
/// shown at, and wrapped as text attachments. The Markdown preview decodes
/// its local images through here too.
///
/// Decoding with ImageIO rather than `NSImage(data:)` keeps a 6000 px page scan
/// from sitting in memory at full size to be drawn 640 pt wide, and applies
/// the EXIF orientation. Vector images (SVG) have no pixel size, so they fall
/// back to `NSImage`.
///
/// Nothing here touches a view or a graphics context, so all of it may run
/// off the main thread: a `CGImage` is made, wrapped, and handed over.
enum EPUBImages {
    static let maxWidth = Design.readingWidth
    static let maxHeight: CGFloat = 800
    /// Refuse to decode anything claiming more pixels than this: a few
    /// kilobytes of PNG can declare a bitmap of several gigabytes.
    private static let maxPixels = 100_000_000

    /// An attachment sized to fit `box`, or `nil` when the bytes are not an
    /// image this system can decode.
    static func attachment(for data: Data, isVector: Bool = false,
                           fitting box: CGSize = CGSize(width: maxWidth, height: maxHeight)) -> NSTextAttachment? {
        guard let decoded = decode(data, isVector: isVector, fitting: box) else { return nil }
        let attachment = NSTextAttachment()
        attachment.image = decoded.image
        attachment.bounds = CGRect(origin: .zero, size: decoded.size)
        return attachment
    }

    /// The cover, with rounded corners and an inner hairline, for the top of
    /// the first page.
    static func coverAttachment(for data: Data) -> NSTextAttachment? {
        let box = CGSize(width: 260, height: 380)
        guard let decoded = decode(data, isVector: false, fitting: box) else { return nil }
        let (image, size) = (decoded.image, decoded.size)
        let rounded = NSImage(size: size, flipped: false) { rect in
            let radius = Design.Radius.block
            let shape = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
            NSGraphicsContext.current?.saveGraphicsState()
            shape.addClip()
            image.draw(in: rect)
            // Stroked inside the clip, so only the inner half shows.
            Design.separator.setStroke()
            shape.lineWidth = 2 * Design.hairline
            shape.stroke()
            NSGraphicsContext.current?.restoreGraphicsState()
            return true
        }
        let attachment = NSTextAttachment()
        attachment.image = rounded
        attachment.bounds = CGRect(origin: .zero, size: size)
        return attachment
    }

    /// A decoded picture: the image, its size in points, and how many pixels
    /// the decode holds in memory (none for a vector image).
    struct Decoded {
        let image: NSImage
        let size: CGSize
        let pixels: Int
    }

    /// `usesDPI` sizes a bitmap the way `NSImage` does, by its resolution, so
    /// a Retina screenshot is half its pixel size in points. `pixelBudget` is
    /// the most pixels the decode may hold; a bitmap that needs more is
    /// refused before it is decoded.
    static func decode(_ data: Data, isVector: Bool, fitting box: CGSize,
                       usesDPI: Bool = false, pixelBudget: Int = .max) -> Decoded? {
        if !isVector, let source = CGImageSourceCreateWithData(data as CFData, nil),
           CGImageSourceGetCount(source) > 0 {
            // A bitmap is decoded here or not at all. Falling through to
            // `NSImage` with one that is over the limit would decode it at
            // full size the first time it is drawn.
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  var width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                  var height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
                  width > 0, height > 0, width <= maxPixels / height
            else { return nil }
            // EXIF orientations 5...8 turn the picture on its side.
            if let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue,
               (5...8).contains(orientation) {
                swap(&width, &height)
            }
            var points: CGFloat = 1
            if usesDPI, let dpi = (properties[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue,
               dpi.isFinite, dpi >= 1 {
                points = 72 / CGFloat(dpi)
            }
            let natural = CGSize(width: CGFloat(width) * points, height: CGFloat(height) * points)
            let scale = min(1, box.width / natural.width, box.height / natural.height)
            let size = CGSize(width: max(1, (natural.width * scale).rounded()),
                              height: max(1, (natural.height * scale).rounded()))
            // Twice the point size, for Retina; never more than the original.
            let pixels = min(CGFloat(max(width, height)), max(size.width, size.height) * 2)
            let ratio = pixels / CGFloat(max(width, height))
            guard Int((CGFloat(width) * ratio).rounded(.up)) * Int((CGFloat(height) * ratio).rounded(.up))
                    <= pixelBudget else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            else { return nil }
            return Decoded(image: NSImage(cgImage: cgImage, size: size), size: size,
                           pixels: cgImage.width * cgImage.height)
        }

        // Vector images only: ImageIO does not open SVG, and a bitmap it
        // would not open has no business being decoded some other way.
        guard isVector || looksLikeSVG(data),
              let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else {
            return nil
        }
        let scale = min(1, box.width / image.size.width, box.height / image.size.height)
        let size = CGSize(width: max(1, (image.size.width * scale).rounded()),
                          height: max(1, (image.size.height * scale).rounded()))
        image.size = size
        return Decoded(image: image, size: size, pixels: 0)
    }

    /// An SVG under another name: books do ship `image/svg+xml` as `.xml`.
    private static func looksLikeSVG(_ data: Data) -> Bool {
        data.prefix(1024).range(of: Data("<svg".utf8)) != nil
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
