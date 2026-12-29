import AppKit

/// Translucent header or footer the content scrolls beneath.
@MainActor
public final class MaterialBar: NSVisualEffectView {

    public enum Edge { case top, bottom }

    private let edge: Edge
    private let stack = NSStackView()
    private var stackTrailing: NSLayoutConstraint!

    /// Set by `install`; also the inset pushed into the scroll views.
    public private(set) var barHeight: CGFloat = 0

    /// `dark` is for content whose canvas is black in every appearance.
    public init(edge: Edge = .top, dark: Bool = false) {
        self.edge = edge
        super.init(frame: .zero)
        material = .headerView
        // Behind-window blending is unreliable in a remote view service.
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

    public static func header(_ summary: String) -> MaterialBar {
        let bar = MaterialBar()
        bar.addSummary(summary)
        return bar
    }

    // MARK: Lines

    @discardableResult
    public func addTitle(_ text: String) -> NSTextField {
        add(text, font: Human.font(.headline, weight: .semibold), color: .labelColor)
    }

    /// e.g. `Swift  ·  12,345 lines`.
    @discardableResult
    public func addSummary(_ text: String) -> NSTextField {
        add(text, font: Human.digits(.subheadline), color: .labelColor)
    }

    /// `selectable` for things people copy, like hashes and links.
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

    /// Trailing-edge view such as a cover.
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

    /// Accessory for files without a cover.
    public func addSymbol(_ name: String) {
        guard let image = Design.symbol(name, size: Design.Space.l) else { return }
        let view = NSImageView(image: image)
        view.contentTintColor = .secondaryLabelColor
        addAccessory(view)
    }

    // MARK: Layout

    /// Insets the scroll views so rows start beyond the bar. Insets accumulate,
    /// so a header and footer can share a scroll view; `content` already in
    /// `container` is left where its caller put it.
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

        // Fixed height, so the inset can be set before the first layout.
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
                // A fresh clip view sits at the origin, now under the bar.
                scroll.contentView.scroll(to: NSPoint(x: 0, y: -insets.top))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
    }

    public func install(over scroll: NSScrollView, in container: NSView) {
        install(over: [scroll], content: scroll, in: container)
    }
}
