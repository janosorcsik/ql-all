import AppKit

/// A footnote, shown over the foot of the reading pane while the sentence
/// that cites it stays where it is.
///
/// A view inside the preview, not a popover: a popover is a window of its
/// own, and a Quick Look preview lives in another process's panel.
@MainActor
final class EPUBNoteCard: NSView {
    var onClose: (() -> Void)?
    /// "Go to Note": the reader wants the note in the book itself.
    var onOpen: (() -> Void)?

    private let material = NSVisualEffectView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let textView: NSTextView
    private let scroll = NSScrollView()
    private var textHeight: NSLayoutConstraint!
    /// A longer note scrolls inside the card; the page behind stays readable.
    private static let maxTextHeight: CGFloat = 220

    init() {
        // TextKit 1, as in the reading pane: `usedRect(for:)` is how the
        // card learns how tall its text is.
        let container = NSTextContainer()
        let layoutManager = NSLayoutManager()
        layoutManager.addTextContainer(container)
        let storage = NSTextStorage()
        storage.addLayoutManager(layoutManager)
        textView = NSTextView(frame: .zero, textContainer: container)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        wantsLayer = true
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
        shadow.shadowBlurRadius = 18
        shadow.shadowOffset = NSSize(width: 0, height: -4)
        self.shadow = shadow

        material.material = .popover
        material.blendingMode = .withinWindow
        material.state = .active
        material.wantsLayer = true
        material.layer?.cornerRadius = 12
        material.layer?.cornerCurve = .continuous
        material.layer?.masksToBounds = true
        material.layer?.borderWidth = 1
        material.translatesAutoresizingMaskIntoConstraints = false
        addSubview(material)

        titleLabel.font = Human.font(.subheadline, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let open = NSButton(title: "Go to Note", target: self, action: #selector(openClicked))
        open.controlSize = .small
        open.bezelStyle = .rounded
        open.font = Human.font(.subheadline)

        let close = NSButton(title: "", target: self, action: #selector(closeClicked))
        close.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close")
        close.imagePosition = .imageOnly
        close.isBordered = false
        close.contentTintColor = .tertiaryLabelColor
        close.toolTip = "Close"

        let header = NSStackView(views: [titleLabel, NSView(), open, close])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8
        header.translatesAutoresizingMaskIntoConstraints = false

        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)

        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false

        material.addSubview(header)
        material.addSubview(scroll)
        textHeight = scroll.heightAnchor.constraint(equalToConstant: 40)
        NSLayoutConstraint.activate([
            material.topAnchor.constraint(equalTo: topAnchor),
            material.leadingAnchor.constraint(equalTo: leadingAnchor),
            material.trailingAnchor.constraint(equalTo: trailingAnchor),
            material.bottomAnchor.constraint(equalTo: bottomAnchor),

            header.topAnchor.constraint(equalTo: material.topAnchor, constant: 10),
            header.leadingAnchor.constraint(equalTo: material.leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: material.trailingAnchor, constant: -10),

            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: material.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: material.trailingAnchor, constant: -16),
            scroll.bottomAnchor.constraint(equalTo: material.bottomAnchor, constant: -14),
            textHeight
        ])
        refreshBorder()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(title: String, text: NSAttributedString) {
        titleLabel.stringValue = title
        textView.textStorage?.setAttributedString(text)
        textView.scroll(.zero)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        fitText()
    }

    /// The card is as tall as its note, up to `maxTextHeight`.
    private func fitText() {
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer,
              scroll.contentSize.width > 0 else { return }
        layoutManager.ensureLayout(for: container)
        let height = min(max(ceil(layoutManager.usedRect(for: container).height), 18), Self.maxTextHeight)
        if abs(textHeight.constant - height) > 0.5 { textHeight.constant = height }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshBorder()
    }

    /// A layer's colour is fixed when it is set; the separator colour is not.
    private func refreshBorder() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            material.layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    // A click on the card is not a click on the page under it.
    override func mouseDown(with event: NSEvent) {}

    @objc private func openClicked() { onOpen?() }
    @objc private func closeClicked() { onClose?() }
}
