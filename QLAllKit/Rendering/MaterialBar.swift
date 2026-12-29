import AppKit

/// The one header (or footer) every preview has: translucent material the
/// content scrolls beneath, a title when the file has a name worth showing,
/// a summary line always, and detail lines for facts worth copying.
///
/// `NSVisualEffectView` brings the scroll-edge look, vibrant labels, and a
/// solid fill when the user has asked for reduced transparency.
@MainActor
public final class MaterialBar: NSVisualEffectView {

    public enum Edge { case top, bottom }

    private let edge: Edge
    private let stack = NSStackView()
    private var stackTrailing: NSLayoutConstraint!

    /// Known after `install`: the measured height, which is also the inset
    /// pushed into the scroll views so the first row starts below the bar.
    public private(set) var barHeight: CGFloat = 0

    /// `dark` pins the bar to the dark appearance, for content whose own
    /// canvas is black in every appearance (NFO art, video). Nothing else.
    public init(edge: Edge = .top, dark: Bool = false) {
        self.edge = edge
        super.init(frame: .zero)
        material = .headerView
        // Blurs the content scrolling underneath; behind-window blending is
        // unreliable in a remote view service anyway.
        blendingMode = .withinWindow
        if dark { appearance = NSAppearance(named: .darkAqua) }
        translatesAutoresizingMaskIntoConstraints = false

        let margin = Design.Margin.chrome
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.Space.xxs
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        stackTrailing = stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -margin)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: Design.Space.xs),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Design.Space.xs),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: margin),
            stackTrailing
        ])
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The usual case: one summary line over one scroll view.
    public static func header(_ summary: String) -> MaterialBar {
        let bar = MaterialBar()
        bar.addSummary(summary)
        return bar
    }

    // MARK: Lines

    /// The file's own name for itself: a book's title, a torrent's name.
    @discardableResult
    public func addTitle(_ text: String) -> NSTextField {
        add(text, font: Human.font(.headline, weight: .semibold), color: .labelColor)
    }

    /// The one-line description every group has: `Swift  ·  12,345 lines`.
    @discardableResult
    public func addSummary(_ text: String) -> NSTextField {
        add(text, font: Human.digits(.subheadline), color: .labelColor)
    }

    /// A further fact. `selectable` for things people copy — hashes, links.
    @discardableResult
    public func addDetail(_ text: String, monospaced: Bool = false, selectable: Bool = false,
                          truncation: NSLineBreakMode = .byTruncatingTail) -> NSTextField {
        let field = add(text,
                        font: monospaced ? Human.mono(.subheadline) : Human.digits(.subheadline),
                        color: .secondaryLabelColor,
                        selectable: selectable)
        field.lineBreakMode = truncation
        return field
    }

    private func add(_ text: String, font: NSFont, color: NSColor,
                     selectable: Bool = false) -> NSTextField {
        let field = selectable ? NSTextField(string: text) : NSTextField(labelWithString: text)
        if selectable {
            field.isEditable = false
            field.isBordered = false
            field.drawsBackground = false
            field.isSelectable = true
        }
        field.font = font
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.translatesAutoresizingMaskIntoConstraints = false
        // An empty line would still take its height.
        field.isHidden = text.isEmpty
        stack.addArrangedSubview(field)
        field.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return field
    }

    /// A view at the trailing edge (a cover), vertically centred. The lines
    /// give up the width it takes.
    public func addAccessory(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        stackTrailing.isActive = false
        NSLayoutConstraint.activate([
            view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Design.Margin.chrome),
            view.centerYAnchor.constraint(equalTo: centerYAnchor),
            view.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: Design.Space.xs),
            stack.trailingAnchor.constraint(equalTo: view.leadingAnchor, constant: -Design.Space.s)
        ])
    }

    /// What kind of container this is, in the accessory's place, for files
    /// that have no cover of their own.
    public func addSymbol(_ name: String) {
        guard let image = Design.symbol(name, size: Design.Space.l) else { return }
        let view = NSImageView(image: image)
        view.contentTintColor = .secondaryLabelColor
        addAccessory(view)
    }

    // MARK: Layout

    /// Pins the bar along its edge of `container` and `content` edge to edge
    /// beneath it, then insets every scroll view given so the rows begin
    /// beyond the bar and only pass under it when scrolled.
    ///
    /// `content` is the view that fills the container — the scroll view
    /// itself in the simple case, a split view holding two of them for a
    /// book. Insets accumulate, so a header and a footer can share a scroll
    /// view. Content already in `container` was placed by its caller (a
    /// second bar) and is left alone.
    public func install(over scrollViews: [NSScrollView], content: NSView, in container: NSView) {
        if content.superview !== container { content.pinEdges(to: container) }
        container.addSubview(self)

        var constraints = [
            leadingAnchor.constraint(equalTo: container.leadingAnchor),
            trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ]
        switch edge {
        case .top: constraints.append(topAnchor.constraint(equalTo: container.topAnchor))
        case .bottom: constraints.append(bottomAnchor.constraint(equalTo: container.bottomAnchor))
        }
        NSLayoutConstraint.activate(constraints)

        // Measure once the lines are in. The bar's height is fixed from here
        // on, which is what lets the inset be set before the first layout.
        layoutSubtreeIfNeeded()
        barHeight = ceil(fittingSize.height)
        heightAnchor.constraint(equalToConstant: barHeight).isActive = true

        for scroll in scrollViews {
            scroll.automaticallyAdjustsContentInsets = false
            var insets = scroll.contentInsets
            switch edge {
            case .top: insets.top += barHeight
            case .bottom: insets.bottom += barHeight
            }
            scroll.contentInsets = insets
            scroll.scrollerInsets = insets
            if edge == .top {
                // A fresh clip view sits at the document's origin, which is
                // now under the bar; start it scrolled up by the inset.
                scroll.contentView.scroll(to: NSPoint(x: 0, y: -insets.top))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
    }

    public func install(over scroll: NSScrollView, in container: NSView) {
        install(over: [scroll], content: scroll, in: container)
    }
}
