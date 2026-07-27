import AppKit
import Foundation

/// The Mobipocket/AZW3 reading pane: a header (title/author/cover) above a
/// single centred reading column — no chapter sidebar, since this parser
/// does not build a table of contents (§9.9's accepted v1 scope).
///
/// Reuses `CenteredColumnTextView` (from the EPUB group) for the same
/// grows-with-the-window reading-column behaviour, and `XHTMLAttributedBuilder`
/// for turning the decompressed HTML into an attributed string — the only
/// thing specific to MOBI here is the header layout and the
/// "content not readable" fallback for HUFF/CDIC/DRM books.
@MainActor
final class MOBIReaderView: NSView {
    private let document: MOBIDocument
    private let theme: Theme
    private let textView = CenteredColumnTextView()
    private let textScroll = NSScrollView()

    init(document: MOBIDocument, theme: Theme) {
        self.document = document
        self.theme = theme
        super.init(frame: .zero)

        wantsLayer = true
        layer?.backgroundColor = theme.background.cgColor

        let header = makeHeader()
        let text = makeTextPane()

        addSubview(header)
        addSubview(text)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            text.topAnchor.constraint(equalTo: header.bottomAnchor),
            text.leadingAnchor.constraint(equalTo: leadingAnchor),
            text.trailingAnchor.constraint(equalTo: trailingAnchor),
            text.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        show()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Construction

    private func makeHeader() -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: document.title)
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.textColor = theme.foreground.nsColor
        title.lineBreakMode = .byTruncatingTail
        title.translatesAutoresizingMaskIntoConstraints = false

        let subtitle = NSTextField(labelWithString: document.summary)
        subtitle.font = .systemFont(ofSize: 11)
        subtitle.textColor = theme.secondary.nsColor
        subtitle.lineBreakMode = .byTruncatingTail
        subtitle.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(title)
        container.addSubview(subtitle)
        var constraints = [
            title.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            title.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
            subtitle.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            subtitle.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10)
        ]

        // The cover, when there is one, sits to the right of the text so the
        // header reads like a book's title page rather than a plain caption.
        if let data = document.coverImage, let image = NSImage(data: data) {
            let cover = NSImageView(image: image)
            cover.imageScaling = .scaleProportionallyUpOrDown
            cover.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(cover)
            constraints += [
                cover.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
                cover.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
                cover.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor, constant: -8),
                cover.widthAnchor.constraint(equalToConstant: 48),
                cover.heightAnchor.constraint(equalToConstant: 64),
                title.trailingAnchor.constraint(lessThanOrEqualTo: cover.leadingAnchor, constant: -12),
                subtitle.trailingAnchor.constraint(lessThanOrEqualTo: cover.leadingAnchor, constant: -12)
            ]
        } else {
            constraints += [
                title.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -16),
                subtitle.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -16)
            ]
        }

        NSLayoutConstraint.activate(constraints)
        return container
    }

    private func makeTextPane() -> NSView {
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = true
        textView.backgroundColor = theme.background.nsColor
        textView.textContainerInset = NSSize(width: 32, height: 24)
        textView.textContainer?.lineFragmentPadding = 0
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false

        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)

        textScroll.documentView = textView
        textScroll.hasVerticalScroller = true
        textScroll.hasHorizontalScroller = false
        textScroll.autohidesScrollers = true
        textScroll.drawsBackground = true
        textScroll.backgroundColor = theme.background.nsColor
        textScroll.translatesAutoresizingMaskIntoConstraints = false
        return textScroll
    }

    // MARK: Content

    private func show() {
        let text: NSAttributedString
        if document.isReadable {
            text = XHTMLAttributedBuilder.build(document.htmlText, theme: theme).text
        } else {
            // HUFF/CDIC compression or DRM: metadata and cover are still
            // valid (built without touching the text records at all), but
            // there is genuinely nothing readable to show — say so rather
            // than leaving a blank pane the user might mistake for a bug.
            text = NSAttributedString(
                string: "This book's text is compressed or protected in a way "
                    + "this preview cannot read. Title and cover are still shown above.",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 13),
                    .foregroundColor: theme.secondary.nsColor
                ]
            )
        }
        textView.textStorage?.setAttributedString(text)
    }
}
