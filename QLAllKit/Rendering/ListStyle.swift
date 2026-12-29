import AppKit

extension NSTableView {
    @MainActor
    func applyListStyle(background: Theme.Color) {
        style = .plain
        rowSizeStyle = .custom
        rowHeight = Design.Space.l
        usesAlternatingRowBackgroundColors = true
        intercellSpacing = NSSize(width: Design.Space.s, height: 0)
        backgroundColor = background.nsColor
    }

    @MainActor
    @discardableResult
    func embed(in container: NSView, scroll: NSScrollView = NSScrollView(),
               background: Theme.Color, horizontal: Bool = false) -> NSScrollView {
        scroll.documentView = self
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = horizontal
        scroll.autohidesScrollers = true
        scroll.backgroundColor = background.nsColor
        scroll.pinEdges(to: container)
        return scroll
    }
}

extension NSTableView {
    @MainActor
    func listCell(_ column: NSTableColumn, _ text: String, font: NSFont, color: NSColor = .labelColor,
                  alignment: NSTextAlignment = .left) -> NSTextField {
        let field = makeView(withIdentifier: column.identifier, owner: nil) as? NSTextField ?? {
            let field = NSTextField(labelWithString: "")
            field.identifier = column.identifier
            field.lineBreakMode = .byTruncatingTail
            field.cell?.usesSingleLineMode = true
            return field
        }()
        field.stringValue = text
        field.font = font
        field.textColor = color
        field.alignment = alignment
        return field
    }
}
