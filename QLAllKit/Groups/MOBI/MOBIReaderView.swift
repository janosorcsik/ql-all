import AppKit
import Foundation

/// The Mobipocket/AZW3 reader: the book's title, author and cover in the
/// header bar over one reading column. This parser builds no table of
/// contents, so there is no sidebar.
@MainActor
final class MOBIReaderView: ThemedBackgroundView, NSTextViewDelegate {

    /// What `content(of:theme:textScale:)` prepares off the main thread: the
    /// whole book's text, when it is readable, and the decoded cover.
    struct Content {
        let text: NSAttributedString?
        let anchors: [String: Int]
        let cover: NSImage?
    }

    /// The cover's height in the header bar.
    private nonisolated static let coverHeight = Design.Space.xxl

    /// Builds the text and decodes the cover. Synchronous, and not
    /// main-actor isolated: a Mobipocket book is one HTML document, so this
    /// is the whole book, and the caller goes through `buildOffMain`.
    nonisolated static func content(of document: MOBIDocument, theme: Theme, textScale: CGFloat) -> Content {
        // Twice the size shown, for Retina.
        let box = CGSize(width: coverHeight * 2, height: coverHeight * 2)
        let cover = document.coverImage.flatMap {
            EPUBImages.decode($0, isVector: false, fitting: box)?.image
        }
        let rendered = text(of: document, theme: theme, textScale: textScale)
        return Content(text: rendered?.text, anchors: rendered?.anchors ?? [:], cover: cover)
    }

    private nonisolated static func text(of document: MOBIDocument, theme: Theme,
                                         textScale: CGFloat) -> XHTMLAttributedBuilder.Rendered? {
        guard document.isReadable else { return nil }
        return XHTMLAttributedBuilder.build(document.htmlText, theme: theme,
                                            context: .init(chapterPath: "", textScale: textScale))
    }

    private let document: MOBIDocument
    private let theme: Theme
    private let textView: ReaderTextView
    private var textScale: CGFloat
    private var anchors: [String: Int]
    private var barHeight: CGFloat = 0
    private var rebuild: Task<Void, Never>?

    init(document: MOBIDocument, theme: Theme, textScale: CGFloat, content: Content) {
        self.document = document
        self.theme = theme
        self.textScale = textScale
        self.anchors = content.anchors
        textView = ReaderTextView(measure: .column, background: theme.background)
        super.init(background: theme.background)

        textView.delegate = self
        textView.setText(content.text ?? unreadable)
        textView.onTextSize = { [weak self] step in self?.stepTextSize(step) }

        let bar = MaterialBar()
        if !document.title.isEmpty { bar.addTitle(document.title) }
        bar.addSummary(document.summary)
        if let image = content.cover { bar.addAccessory(Self.coverView(image)) }
        bar.install(over: textView.scrollView, in: self)
        barHeight = bar.barHeight
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Copy protection or HUFF/CDIC packing: the metadata and cover are
    /// still good, only the text is out of reach. Say so.
    private var unreadable: NSAttributedString {
        NSAttributedString(string: document.unreadableReason, attributes: [
            .font: NSFont.systemFont(ofSize: Design.TypeSize.reading * textScale),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
    }

    private static func coverView(_ image: NSImage) -> NSView {
        let view = NSImageView(image: image)
        view.imageScaling = .scaleProportionallyUpOrDown
        view.wantsLayer = true
        view.layer?.cornerRadius = Design.Radius.chip
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        let aspect = image.size.height > 0 ? image.size.width / image.size.height : 0.75
        NSLayoutConstraint.activate([
            view.heightAnchor.constraint(equalToConstant: coverHeight),
            view.widthAnchor.constraint(equalToConstant: (coverHeight * aspect).rounded()),
        ])
        return view
    }

    // MARK: Text size

    /// Rebuilds the book at the new size and keeps the same share of it
    /// above the fold. The whole book is one document, so this runs off main.
    private func stepTextSize(_ step: Int) {
        guard document.isReadable, let next = BookTextScale.next(after: textScale, step: step) else { return }
        textScale = next
        let fraction = readFraction
        let (document, theme) = (self.document, self.theme)
        rebuild?.cancel()
        rebuild = Task { @MainActor [weak self] in
            guard let rendered = try? await buildOffMain({
                Self.text(of: document, theme: theme, textScale: next)
            }), let self, !Task.isCancelled else { return }
            anchors = rendered.anchors
            textView.setText(rendered.text)
            scroll(to: Int((CGFloat(rendered.text.length) * fraction).rounded()))
        }
    }

    /// How far into the text the top of the reading area is, 0...1.
    private var readFraction: CGFloat {
        let length = textView.textStorage?.length ?? 0
        guard length > 0 else { return 0 }
        let visible = textView.scrollView.documentVisibleRect
        let index = textView.characterIndexForInsertion(at: NSPoint(x: textView.bounds.midX,
                                                                    y: visible.minY + barHeight))
        return CGFloat(index) / CGFloat(length)
    }

    private func scroll(to index: Int) {
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer,
              let length = textView.textStorage?.length, length > 0 else { return }
        let glyph = layoutManager.glyphIndexForCharacter(at: min(max(index, 0), length - 1))
        let rect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        let y = rect.minY + textView.textContainerOrigin.y - barHeight - Design.Space.xs
        textView.scrollView.contentView.scroll(to: NSPoint(x: 0, y: max(-barHeight, y)))
        textView.scrollView.reflectScrolledClipView(textView.scrollView.contentView)
    }

    // MARK: NSTextViewDelegate

    /// Only links to a place inside this book go anywhere; the rest stay put.
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = link as? URL, let target = EPUBLink.target(of: url) else { return true }
        if let fragment = target.fragment, let index = anchors[fragment] { scroll(to: index) }
        return true
    }
}
