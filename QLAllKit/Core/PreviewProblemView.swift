import AppKit

/// What went wrong, worded for the person looking at the panel: what the file
/// is (too large, empty, locked, damaged) rather than that reading it failed,
/// since most of these files were read without any trouble.
public struct PreviewProblem: Equatable, Sendable {
    /// SF Symbol name.
    public let symbol: String
    public let title: String
    public let detail: String

    public init(group: PreviewGroup, error: Error) {
        let noun = group.fileNoun
        guard let ours = error as? QLAllError else {
            let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            symbol = "doc.questionmark"
            title = "Couldn't open this \(noun)"
            detail = text.isEmpty ? "Something in the file couldn't be understood." : Self.sentence(text)
            return
        }

        switch ours {
        case let .fileTooLarge(actual, limit):
            symbol = "doc.badge.ellipsis"
            title = "This \(noun) is too large to preview"
            detail = "It is \(Human.bytes(actual)), and previews here stop at \(Human.bytes(limit))."

        case .empty:
            symbol = "tray"
            title = "This \(noun) is empty"
            switch group {
            case .archive: detail = "It holds no files or folders."
            case .torrent: detail = "It lists no files."
            case .epub: detail = "It has no text to show."
            default: detail = "There is nothing in it to show."
            }

        case let .protected(scheme):
            symbol = "lock"
            switch group {
            case .archive:
                title = "This archive is password-protected"
                detail = "Its contents can't be listed without the password."
            case .epub:
                title = "This book is copy-protected"
                detail = scheme.map { "Its text is encrypted with \($0), so there is nothing readable to show." }
                    ?? "Its text is encrypted, so there is nothing readable to show."
            default:
                title = "This \(noun) is protected"
                detail = scheme.map { "It is locked with \($0)." } ?? "It can't be read without its key."
            }

        case let .unsupported(what):
            symbol = "doc.questionmark"
            title = "Can't preview this \(noun)"
            detail = "It uses \(what), which this preview doesn't read."

        case .notText:
            symbol = "doc.questionmark"
            title = "Couldn't read this \(noun)"
            detail = "It doesn't look like text."

        case let .malformed(why):
            let reason = QLAllError.tidy(why)
            if reason.localizedCaseInsensitiveContains("too long") {
                symbol = "clock"
                title = "This \(noun) took too long to open"
                detail = "Reading it was stopped after the time a preview is allowed."
            } else {
                symbol = "exclamationmark.triangle"
                title = "This \(noun) seems to be damaged"
                detail = Self.explanation(of: reason, group: group)
            }
        }
    }

    /// libarchive's one message for "this is not an archive at all" says
    /// nothing to someone who double-checked the file's extension.
    private static func explanation(of reason: String, group: PreviewGroup) -> String {
        if reason.localizedCaseInsensitiveContains("unrecognized archive format") {
            return group == .epub
                ? "It isn't the ZIP archive an EPUB should be."
                : "It doesn't look like any archive format this preview knows."
        }
        return sentence(reason)
    }

    private static func sentence(_ text: String) -> String {
        let capitalised = text.prefix(1).uppercased() + text.dropFirst()
        return capitalised.hasSuffix(".") ? capitalised : capitalised + "."
    }
}

/// What the panel shows when a group that owns its file type cannot show the
/// file, instead of Quick Look's generic document icon.
@MainActor
public final class PreviewProblemView: ThemedBackgroundView {

    public init(group: PreviewGroup, error: Error, theme: Theme = .editor) {
        super.init(background: theme.background)

        let problem = PreviewProblem(group: group, error: error)

        let symbol = NSImageView(image: Design.symbol(problem.symbol, size: Design.Space.xl)
            ?? Design.symbol("doc.questionmark", size: Design.Space.xl) ?? NSImage())
        symbol.contentTintColor = .secondaryLabelColor

        let title = NSTextField(wrappingLabelWithString: problem.title)
        title.font = .systemFont(ofSize: Design.TypeSize.h3, weight: .semibold)
        title.textColor = .labelColor
        title.alignment = .center

        let detail = NSTextField(wrappingLabelWithString: problem.detail)
        detail.font = .systemFont(ofSize: Design.TypeSize.ui)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .center

        let stack = NSStackView(views: [symbol, title, detail])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = Design.Space.xs
        stack.setCustomSpacing(Design.Space.m, after: symbol)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: Design.readingWidth / 2),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: Design.Margin.column),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Design.Margin.column)
        ])
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
