import AppKit

/// What the panel shows when a group that owns its file type cannot read the
/// file: one plain sentence about what happened, in the panel's own colours,
/// instead of Quick Look's generic document icon.
@MainActor
public final class PreviewProblemView: ThemedBackgroundView {

    public init(group: PreviewGroup, error: Error, theme: Theme = .editor) {
        super.init(background: theme.background)

        let symbol = NSImageView()
        symbol.image = NSImage(systemSymbolName: "doc.questionmark", accessibilityDescription: nil)
        symbol.symbolConfiguration = .init(pointSize: 40, weight: .light)
        symbol.contentTintColor = theme.secondary.nsColor

        let title = NSTextField(wrappingLabelWithString: "Couldn't read this \(group.fileNoun).")
        title.font = Human.font(.title3, weight: .semibold)
        title.textColor = theme.foreground.nsColor
        title.alignment = .center

        let detail = NSTextField(wrappingLabelWithString: Self.sentence(for: error))
        detail.font = Human.font(.body)
        detail.textColor = theme.secondary.nsColor
        detail.alignment = .center

        let stack = NSStackView(views: [symbol, title, detail])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.setCustomSpacing(16, after: symbol)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -12),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 380),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -32)
        ])
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Our own errors already read as sentences. Anything else — a Foundation
    /// or libarchive error — is trimmed of its code and domain noise.
    private static func sentence(for error: Error) -> String {
        if let ours = error as? QLAllError, let text = ours.errorDescription { return text }
        let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "Something in the file couldn't be understood." }
        return text.hasSuffix(".") ? text : text + "."
    }
}
