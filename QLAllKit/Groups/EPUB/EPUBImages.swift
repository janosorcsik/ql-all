import AppKit
import ImageIO

/// ImageIO downsamples to display size (unlike `NSImage(data:)`) and applies EXIF
/// orientation; SVG falls back to `NSImage`. Touches no view, so safe off the main thread.
enum EPUBImages {
    static let maxWidth = Design.readingWidth
    static let maxHeight: CGFloat = 800
    /// A few kilobytes of PNG can declare a bitmap of several gigabytes.
    private static let maxPixels = 100_000_000

    static func attachment(for data: Data, isVector: Bool = false,
                           fitting box: CGSize = CGSize(width: maxWidth, height: maxHeight)) -> NSTextAttachment? {
        guard let decoded = decode(data, isVector: isVector, fitting: box) else { return nil }
        let attachment = NSTextAttachment()
        attachment.image = decoded.image
        attachment.bounds = CGRect(origin: .zero, size: decoded.size)
        return attachment
    }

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

    struct Decoded {
        let image: NSImage
        let size: CGSize
        let pixels: Int
    }

    /// `usesDPI` sizes by resolution like `NSImage`, so a Retina screenshot is half its pixel size.
    static func decode(_ data: Data, isVector: Bool, fitting box: CGSize,
                       usesDPI: Bool = false, pixelBudget: Int = .max) -> Decoded? {
        if !isVector, let source = CGImageSourceCreateWithData(data as CFData, nil),
           CGImageSourceGetCount(source) > 0 {
            // Never fall through to `NSImage`: it would decode an oversized bitmap at full size.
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

        // ImageIO does not open SVG.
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
