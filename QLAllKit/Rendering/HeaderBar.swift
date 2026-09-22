import AppKit

/// The one-line summary above a scrolling preview, as a translucent material
/// the content scrolls beneath — the way the system's own previews (PDF,
/// Pages) sit their chrome on the page rather than above it.
///
/// `NSVisualEffectView` does the rest of the platform's work for free: the
/// `.headerView` material picks up the scroll-edge look, label colours become
/// vibrant over it, and it turns solid by itself when the user has asked for
/// reduced transparency.
@MainActor
public final class HeaderBar: NSVisualEffectView {
    private let label: NSTextField
    /// Fixed so the scroll view's content inset can be set before the first
    /// layout pass, instead of chasing a height that settles a frame later.
    public let barHeight: CGFloat

    public init(text: String, theme: Theme) {
        label = NSTextField(labelWithString: text)
        label.font = Human.font(.subheadline, weight: .medium)
        label.textColor = theme.secondary.nsColor
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        barHeight = ceil(label.intrinsicContentSize.height) + 16

        super.init(frame: .zero)
        material = .headerView
        // Blur what is behind us *inside* the window — that is the content
        // scrolling underneath, which is exactly the effect wanted. Behind-
        // window blending is unreliable in a remote view service anyway.
        blendingMode = .withinWindow
        translatesAutoresizingMaskIntoConstraints = false

        addSubview(label)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: barHeight),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Pins the bar across the top of `container` and `scroll` edge to edge
    /// beneath it, then insets the scrolled content so the first row starts
    /// below the bar and only later rows pass under it.
    public func install(over scroll: NSScrollView, in container: NSView) {
        scroll.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(scroll)
        container.addSubview(self)

        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: container.topAnchor),
            leadingAnchor.constraint(equalTo: container.leadingAnchor),
            trailingAnchor.constraint(equalTo: container.trailingAnchor),

            scroll.topAnchor.constraint(equalTo: container.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: barHeight, left: 0, bottom: 0, right: 0)
        scroll.scrollerInsets = NSEdgeInsets(top: barHeight, left: 0, bottom: 0, right: 0)
        // A fresh clip view sits at the document's origin, which is now under
        // the bar; start it scrolled up by the inset so row one is visible.
        scroll.contentView.scroll(to: NSPoint(x: 0, y: -barHeight))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}
