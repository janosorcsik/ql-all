import AppKit

/// The suite's design tokens. Every margin, radius, type size and duration in
/// a preview comes from here, so that two panels opened one after the other
/// read as one product. A literal number in a renderer is a bug unless it is
/// the content's own geometry (a video frame, a NFO cell).
///
/// The scale is deliberately short. When a value is not on it, round to the
/// nearest step rather than adding a step.
public enum Design {

    // MARK: Space

    /// The 4-point grid. Nothing else.
    public enum Space {
        public static let xxs: CGFloat = 4
        public static let xs: CGFloat = 8
        public static let s: CGFloat = 12
        public static let m: CGFloat = 16
        public static let l: CGFloat = 24
        public static let xl: CGFloat = 32
        public static let xxl: CGFloat = 48
    }

    /// Distance from a view's edge to its content.
    public enum Margin {
        /// Bars, list rows, popovers, and code beside its line-number gutter.
        public static let chrome = Space.m
        /// A page of text with nothing beside it: prose, NFO art.
        public static let page = Space.l
        /// Least margin either side of a reading column.
        public static let column = Space.xl
    }

    /// Widest a column of prose gets, around 75 characters at reading size.
    public static let readingWidth: CGFloat = 680

    /// One nesting level: lists, quotes, table indents.
    public static let indent = Space.l

    // MARK: Shape

    /// Corner radii. A shape inside another uses `outer - padding`, so the
    /// curves stay concentric.
    public enum Radius {
        /// Inline code, badges.
        public static let chip: CGFloat = 4
        /// Code blocks, covers, images, tiles.
        public static let block: CGFloat = 6
    }

    /// The one border the suite draws: a device pixel in the separator colour,
    /// for whatever context is being drawn into. Layout reserves a whole point.
    public static var hairline: CGFloat {
        let scale = abs(NSGraphicsContext.current?.cgContext.userSpaceToDeviceSpaceTransform.a ?? 2)
        return 1 / max(scale, 1)
    }

    public static var separator: NSColor { .separatorColor }

    /// The one tint behind code, blocks and chips.
    public static var fill: NSColor { .quaternarySystemFill }

    // MARK: Type

    /// Point sizes. Weights are regular and semibold, never anything else.
    public enum TypeSize {
        /// Running prose: Markdown, books.
        public static let reading: CGFloat = 17
        /// Code blocks and source files.
        public static let code: CGFloat = 15
        /// Lists, tables, bars, captions.
        public static let ui: CGFloat = 13
        public static let h1: CGFloat = 28
        public static let h2: CGFloat = 22
        public static let h3: CGFloat = 17
    }

    /// Line height for prose, as a multiple of the font's own.
    public static let readingLeading: CGFloat = 1.4
    /// Line height for code.
    public static let codeLeading: CGFloat = 1.35
    /// Line height for headings, table cells and notes: short runs that
    /// would look loose at prose leading.
    public static let compactLeading: CGFloat = 1.2

    /// SF Mono at `size`.
    public static func mono(_ size: CGFloat = TypeSize.code, weight: NSFont.Weight = .regular) -> NSFont {
        .monospacedSystemFont(ofSize: size, weight: weight)
    }

    /// The exact line height of `font`, rounded up so that rows of glyphs
    /// never wobble by a fraction of a point.
    public static func lineHeight(of font: NSFont) -> CGFloat {
        (font.ascender - font.descender + font.leading).rounded(.up)
    }

    // MARK: Symbols

    /// SF Symbols, all at one configuration.
    @MainActor
    public static func symbol(_ name: String, size: CGFloat = TypeSize.ui,
                              weight: NSFont.Weight = .regular) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight, scale: .medium))
    }

    // MARK: Motion

    public enum Motion {
        public static let duration: TimeInterval = 0.2
        public static var timing: CAMediaTimingFunction { CAMediaTimingFunction(name: .easeOut) }

        /// Runs `changes` animated, or at once when the user has asked for
        /// less motion. Animate opacity only; nothing in a preview slides.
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

// MARK: - Layout helpers

public extension NSView {
    /// Pins the receiver to every edge of `container`, adding it first if needed.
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
    /// An image view that fills whatever room it is given and never asks for more.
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
