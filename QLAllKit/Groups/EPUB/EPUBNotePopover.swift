import AppKit

/// A footnote in a popover, pointing at the reference that cites it, so the
/// sentence stays where it is.
@MainActor
final class EPUBNotePopover: NSObject, NSPopoverDelegate {
    var onClose: (() -> Void)?
    /// "Go to Note": the reader wants the note in the book itself.
    var onOpen: (() -> Void)?

    private let popover = NSPopover()
    private let text = ReaderTextView(measure: .page, background: Theme.editor.background,
                                      inset: NSSize(width: Design.Margin.chrome, height: Design.Margin.chrome))
    private let titleLabel = NSTextField(labelWithString: "")
    private var textHeight: NSLayoutConstraint!

    private static let width: CGFloat = 420
    /// A longer note scrolls inside the popover.
    private static let maxTextHeight: CGFloat = 240

    var isShown: Bool { popover.isShown }

    override init() {
        super.init()
        text.drawsBackground = false
        text.scrollView.drawsBackground = false

        titleLabel.font = Human.font(.subheadline)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let open = NSButton(title: "Go to Note", target: self, action: #selector(openClicked))
        open.controlSize = .small

        let footer = NSStackView(views: [titleLabel, open])
        footer.orientation = .horizontal
        footer.distribution = .fill
        footer.spacing = Design.Space.s
        footer.edgeInsets = NSEdgeInsets(top: 0, left: Design.Margin.chrome,
                                         bottom: Design.Space.s, right: Design.Margin.chrome)

        let stack = NSStackView(views: [text.scrollView, footer])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        textHeight = text.scrollView.heightAnchor.constraint(equalToConstant: Design.Space.xxl)
        NSLayoutConstraint.activate([stack.widthAnchor.constraint(equalToConstant: Self.width), textHeight])

        let controller = NSViewController()
        controller.view = stack
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.delegate = self
    }

    func show(title: String, text note: NSAttributedString, relativeTo rect: NSRect, of view: NSView) {
        titleLabel.stringValue = title
        text.setText(note)
        text.scroll(.zero)
        textHeight.constant = fittingHeight()
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // Above the reference (the view is flipped): the lines after it are
        // the ones about to be read.
        popover.show(relativeTo: rect, of: view, preferredEdge: .minY)
    }

    func close() {
        if popover.isShown { popover.performClose(nil) }
    }

    /// As tall as the note, up to `maxTextHeight`.
    private func fittingHeight() -> CGFloat {
        guard let layoutManager = text.layoutManager, let container = text.textContainer else {
            return Self.maxTextHeight
        }
        container.containerSize = NSSize(width: Self.width - 2 * Design.Margin.chrome,
                                         height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: container)
        let used = ceil(layoutManager.usedRect(for: container).height)
        return min(used + 2 * Design.Margin.chrome, Self.maxTextHeight)
    }

    /// Arrives after the close animation; by then the next note may be up.
    func popoverDidClose(_ notification: Notification) {
        if !popover.isShown { onClose?() }
    }

    @objc private func openClicked() {
        close()
        onOpen?()
    }
}
