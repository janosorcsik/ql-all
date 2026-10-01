import AppKit

/// The chrome above (or below) a scrolling preview, as a translucent material
/// the content scrolls beneath — the way the system's own previews (PDF,
/// Pages) sit their chrome on the page rather than above it.
///
/// One bar, one look, for every group: a title line when the file has a name
/// worth showing (a book, a torrent), a summary line always, and detail lines
/// where there are facts a person may want to copy (an info hash). Because
/// each group used to lay out its own header, no two of them agreed on
/// spacing, weight or material; now they cannot disagree.
///
/// `NSVisualEffectView` does the rest of the platform's work for free: the
/// `.headerView` material picks up the scroll-edge look, label colours become
/// vibrant over it, and it turns solid by itself when the user has asked for
/// reduced transparency.
@MainActor
public final class MaterialBar: NSVisualEffectView {

    public enum Edge { case top, bottom }

    public let edge: Edge
    private let theme: Theme
    private let stack = NSStackView()
    private var stackTrailing: NSLayoutConstraint!

    /// Known after `install`: the measured height, which is also the inset
    /// pushed into the scroll views so that the first (or last) row is not
    /// hidden under the bar.
    public private(set) var barHeight: CGFloat = 0

    public init(theme: Theme, edge: Edge = .top) {
        self.theme = theme
        self.edge = edge
        super.init(frame: .zero)
        material = .headerView
        // Blur what is behind us *inside* the window — that is the content
        // scrolling underneath, which is exactly the effect wanted. Behind-
        // window blending is unreliable in a remote view service anyway.
        blendingMode = .withinWindow
        translatesAutoresizingMaskIntoConstraints = false

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        stackTrailing = stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stackTrailing
        ])
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The usual case: one summary line over one scroll view.
    public static func header(_ summary: String, theme: Theme) -> MaterialBar {
        let bar = MaterialBar(theme: theme)
        bar.addSummary(summary)
        return bar
    }

    // MARK: Lines

    /// The file's own name — a book title, a torrent name.
    @discardableResult
    public func addTitle(_ text: String) -> NSTextField {
        add(text, font: Human.font(.title3, weight: .semibold), color: theme.foreground.nsColor)
    }

    /// The one-line description every group has: `Swift · 12,345 lines`.
    @discardableResult
    public func addSummary(_ text: String) -> NSTextField {
        add(text, font: Human.font(.subheadline, weight: .medium), color: theme.secondary.nsColor)
    }

    /// A further fact. `selectable` for things people copy — hashes, links.
    @discardableResult
    public func addDetail(_ text: String, monospaced: Bool = false, selectable: Bool = false,
                          truncation: NSLineBreakMode = .byTruncatingTail) -> NSTextField {
        let field = add(text,
                        font: monospaced ? Human.mono(.subheadline) : Human.font(.subheadline),
                        color: theme.secondary.nsColor,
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
        stack.addArrangedSubview(field)
        field.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return field
    }

    /// A control at the trailing edge of the bar (a text-size stepper, say).
    /// The lines give up the width it takes.
    public func addAccessory(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        stackTrailing.isActive = false
        NSLayoutConstraint.activate([
            view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            view.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: view.leadingAnchor, constant: -12)
        ])
    }

    // MARK: Layout

    /// Pins the bar along its edge of `container` and `content` edge to edge
    /// beneath it, then insets every scroll view given so the rows begin
    /// beyond the bar and only pass under it when scrolled.
    ///
    /// `content` is the view that fills the container — the scroll view
    /// itself in the simple case, a split view holding two of them for a
    /// book. Insets accumulate, so a header and a footer can share a scroll
    /// view.
    public func install(over scrollViews: [NSScrollView], content: NSView, in container: NSView) {
        content.translatesAutoresizingMaskIntoConstraints = false
        if content.superview !== container { container.addSubview(content) }
        container.addSubview(self)

        var constraints = [
            leadingAnchor.constraint(equalTo: container.leadingAnchor),
            trailingAnchor.constraint(equalTo: container.trailingAnchor),
            content.topAnchor.constraint(equalTo: container.topAnchor),
            content.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: container.bottomAnchor)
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
