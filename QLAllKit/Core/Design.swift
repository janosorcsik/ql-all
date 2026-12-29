import AppKit

/// Design tokens. A literal number in a renderer is a bug unless it is the
/// content's own geometry; round to the nearest step rather than adding one.
public enum Design {

    public enum Space {
        public static let xxs: CGFloat = 4
        public static let xs: CGFloat = 8
        public static let s: CGFloat = 12
        public static let m: CGFloat = 16
        public static let l: CGFloat = 24
        public static let xl: CGFloat = 32
        public static let xxl: CGFloat = 48
    }

    public enum Margin {
        /// Bars, list rows, popovers, code beside a gutter.
        public static let chrome = Space.m
        /// Prose, NFO art.
        public static let page = Space.l
        /// Least margin either side of a reading column.
        public static let column = Space.xl
    }

    /// About 75 characters at reading size.
    public static let readingWidth: CGFloat = 680

    public static let indent = Space.l

    /// Nested shapes use `outer - padding` to stay concentric.
    public enum Radius {
        public static let chip: CGFloat = 4
        public static let block: CGFloat = 6
    }

    /// One device pixel in the current context; layout reserves a whole point.
    public static var hairline: CGFloat {
        let scale = abs(NSGraphicsContext.current?.cgContext.userSpaceToDeviceSpaceTransform.a ?? 2)
        return 1 / max(scale, 1)
    }

    public static var separator: NSColor { .separatorColor }

    public static var fill: NSColor { .quaternarySystemFill }

    /// Points. Weights are regular and semibold only.
    public enum TypeSize {
        public static let reading: CGFloat = 17
        public static let code: CGFloat = 15
        /// Lists, tables, bars, captions.
        public static let ui: CGFloat = 13
        public static let h1: CGFloat = 28
        public static let h2: CGFloat = 22
        public static let h3: CGFloat = 17
    }

    /// Line height multiples.
    public static let readingLeading: CGFloat = 1.4
    public static let codeLeading: CGFloat = 1.35
    /// Headings, table cells and notes: short runs look loose at prose leading.
    public static let compactLeading: CGFloat = 1.2

    public static func mono(_ size: CGFloat = TypeSize.code, weight: NSFont.Weight = .regular) -> NSFont {
        .monospacedSystemFont(ofSize: size, weight: weight)
    }

    /// Rounded up so rows of glyphs never wobble by a fraction of a point.
    public static func lineHeight(of font: NSFont) -> CGFloat {
        (font.ascender - font.descender + font.leading).rounded(.up)
    }

    @MainActor
    public static func symbol(_ name: String, size: CGFloat = TypeSize.ui,
                              weight: NSFont.Weight = .regular) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight, scale: .medium))
    }

    public enum Motion {
        public static let duration: TimeInterval = 0.2
        public static var timing: CAMediaTimingFunction { CAMediaTimingFunction(name: .easeOut) }

        /// Instant under Reduce Motion. Animate opacity only; nothing slides.
        @MainActor
        public static func fade(_ changes: @escaping () -> Void, completion: (() -> Void)? = nil) {
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
                changes()
                completion?()
                return
            }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = duration
                context.timingFunction = timing
                context.allowsImplicitAnimation = true
                changes()
            }, completionHandler: completion)
        }
    }
}

public extension NSView {
    /// Adds the receiver to `container` first if needed.
    @MainActor
    func pinEdges(to container: NSView, insets: NSEdgeInsets = NSEdgeInsetsZero) {
        translatesAutoresizingMaskIntoConstraints = false
        if superview !== container { container.addSubview(self) }
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: insets.left),
            trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -insets.right),
            topAnchor.constraint(equalTo: container.topAnchor, constant: insets.top),
            bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -insets.bottom),
        ])
    }
}

public extension NSImageView {
    /// Fills whatever room it is given and never asks for more.
    @MainActor
    static func filling(_ image: NSImage?) -> NSImageView {
        let view = NSImageView()
        view.image = image
        view.imageScaling = .scaleProportionallyUpOrDown
        view.imageAlignment = .alignCenter
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            view.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: axis)
            view.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: axis)
        }
        return view
    }
}
