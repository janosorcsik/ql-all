//
//  LaTeXReaderView.swift
//  QLAllKit
//
//  The reading pane for interpreted LaTeX (§9.6). Structurally a stripped
//  CodeReaderView: header + scrolling NSTextView, no line-number gutter,
//  because this shows interpreted prose, not raw source lines.
//

import AppKit
import Foundation

@MainActor
final class LaTeXReaderView: NSView {
    private let theme: Theme
    private let textView = NSTextView()
    private let scroll = NSScrollView()

    init(document: LaTeXDocument, theme: Theme) {
        self.theme = theme
        super.init(frame: .zero)

        wantsLayer = true
        layer?.backgroundColor = theme.background.cgColor

        let header = makeHeader(for: document)
        addSubview(header)
        configureTextView(document: document)
        addSubview(scroll)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),

            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func makeHeader(for document: LaTeXDocument) -> NSView {
        let parts = ["LaTeX", "\(document.lineCount) lines"]
        let label = NSTextField(labelWithString: parts.joined(separator: "  ·  "))
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = theme.secondary.nsColor
        label.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor,
                                            constant: -16),
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8)
        ])
        return container
    }

    private func configureTextView(document: LaTeXDocument) {
        let attributed = LaTeXAttributedBuilder.build(document, theme: theme)

        // Same trap as CodePreviewRenderer: a scroll view's document view must
        // keep the autoresizing path. Turning it off handed the frame to Auto
        // Layout, which had no constraints for it and solved it to zero width;
        // with widthTracksTextView = true the container then also collapsed, so
        // no line fragments were laid out at all and the pane was blank.
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = true
        textView.backgroundColor = theme.background.nsColor
        textView.textContainerInset = NSSize(width: 32, height: 24)
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.usesFindBar = false

        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                  height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true

        textView.textStorage?.setAttributedString(attributed)

        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerKnobStyle = .light
        scroll.drawsBackground = true
        scroll.backgroundColor = theme.background.nsColor
        scroll.documentView = textView
    }
}
