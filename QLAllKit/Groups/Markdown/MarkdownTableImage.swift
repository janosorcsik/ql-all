import AppKit
import Markdown

/// Draws a GFM table as a picture: proportional type, inline formatting kept
/// inside the cells and rules between the rows.
///
/// TextKit has no table layout, and a monospaced character grid (the fallback
/// in `MarkdownAttributedBuilder`) misaligns as soon as a cell holds an emoji
/// or a wide glyph, because it counts characters rather than measuring them.
/// Drawing the cells into an image measures them in points instead.
///
/// The price is that the table is one attachment: it cannot be selected,
/// copied or found with ⌘F, and links inside it are not clickable.
///
/// Column sizing and cell drawing are adapted from swift-markdown-engine's
/// `MarkdownStyler+Tables.swift` (https://github.com/nodes-app/swift-markdown-engine),
/// Copyright Luca Chen, Apache License 2.0.
enum MarkdownTableImage {
    struct Style {
        var border: NSColor
        /// The rule under the header row.
        var headerBorder: NSColor
        /// Height of a row whose cells are all empty.
        var lineHeight: CGFloat
    }

    private static let cellHPadding: CGFloat = 8
    private static let cellVPadding: CGFloat = 8
    private static let borderWidth: CGFloat = 1
    private static let minColumnContentWidth: CGFloat = 16

    /// Tallest table drawn as an image, in points. Past this the backing
    /// bitmap becomes hundreds of megabytes; the caller falls back to text.
    private static let maxHeight: CGFloat = 12_000

    private static let drawingOptions: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    /// `nil` when the table cannot be drawn within `availableWidth` without
    /// breaking words apart, or would be implausibly tall. The caller then
    /// uses the text grid, which can hard-wrap anything.
    ///
    /// `rows[0]` is the header. Every row must already be padded to
    /// `alignments.count` cells.
    static func render(rows: [[NSAttributedString]],
                       alignments: [Table.ColumnAlignment?],
                       availableWidth: CGFloat,
                       style: Style) -> NSImage? {
        let columnCount = alignments.count
        guard columnCount > 0, !rows.isEmpty,
              rows.allSatisfy({ $0.count == columnCount }) else { return nil }

        // CSS automatic table layout (W3C 17.5.2.2): each column has a maximum
        // width (content on one line) and a minimum width (its widest word).
        var maxWidths = [CGFloat](repeating: minColumnContentWidth, count: columnCount)
        var minWidths = [CGFloat](repeating: minColumnContentWidth, count: columnCount)
        for row in rows {
            for (column, cell) in row.enumerated() {
                maxWidths[column] = max(maxWidths[column], naturalWidth(cell))
                minWidths[column] = max(minWidths[column], widestUnbreakableSegment(cell))
            }
        }

        // Everything fits on one line → natural widths. Too wide → shrink, but
        // never below a column's widest word, sharing the slack above the
        // minimums in proportion to each column's stretch. Even the minimums
        // do not fit → give up and let the text grid wrap mid-word.
        let chrome = CGFloat(columnCount - 1) * 2 * cellHPadding + CGFloat(columnCount + 1) * borderWidth
        let contentAvailable = availableWidth - chrome
        let sumMax = maxWidths.reduce(0, +)
        let sumMin = minWidths.reduce(0, +)
        var columnWidths = maxWidths
        if sumMax > contentAvailable {
            guard sumMin <= contentAvailable else { return nil }
            let extra = contentAvailable - sumMin
            let totalStretch = sumMax - sumMin
            columnWidths = zip(minWidths, maxWidths).map { low, high in
                totalStretch > 0 ? low + (high - low) / totalStretch * extra : low
            }
        }

        let aligned = rows.map { row in
            row.enumerated().map { column, cell in
                withAlignment(cell, alignments[column], lineHeight: style.lineHeight)
            }
        }

        var rowHeights: [CGFloat] = []
        rowHeights.reserveCapacity(aligned.count)
        for row in aligned {
            var height = style.lineHeight
            for (column, cell) in row.enumerated() {
                height = max(height, cellHeight(cell, width: columnWidths[column]))
            }
            rowHeights.append(height)
        }

        let totalWidth = columnWidths.reduce(0, +) + chrome
        let totalHeight = rowHeights.reduce(0) { $0 + $1 + 2 * cellVPadding }
            + CGFloat(rows.count + 1) * borderWidth
        guard totalHeight <= maxHeight else { return nil }
        let size = NSSize(width: ceil(totalWidth), height: ceil(totalHeight))

        // First column flush left, last flush right, as in the prose table.
        func padLeft(_ column: Int) -> CGFloat { column == 0 ? 0 : cellHPadding }
        func padRight(_ column: Int) -> CGFloat { column == columnCount - 1 ? 0 : cellHPadding }
        var columnLeft = [CGFloat](repeating: borderWidth, count: columnCount + 1)
        for column in 0..<columnCount {
            columnLeft[column + 1] = columnLeft[column] + padLeft(column) + columnWidths[column] + padRight(column) + borderWidth
        }
        var rowTop = [CGFloat](repeating: borderWidth, count: rows.count + 1)
        for row in rows.indices {
            rowTop[row + 1] = rowTop[row] + rowHeights[row] + 2 * cellVPadding + borderWidth
        }

        // A drawing handler rather than a bitmap: it runs at display time, so
        // the theme's dynamic colours resolve against the live appearance.
        return NSImage(size: size, flipped: true) { _ in
            // Rules between rows only, no box and no column lines: the
            // typography design's table.
            for row in 1..<rows.count {
                let y = rowTop[row] - borderWidth / 2
                let rule = NSBezierPath()
                rule.move(to: NSPoint(x: 0, y: y))
                rule.line(to: NSPoint(x: size.width, y: y))
                rule.lineWidth = borderWidth
                (row == 1 ? style.headerBorder : style.border).setStroke()
                rule.stroke()
            }

            for (rowIndex, row) in aligned.enumerated() {
                for (column, cell) in row.enumerated() {
                    let rect = NSRect(x: columnLeft[column] + padLeft(column),
                                      y: rowTop[rowIndex] + cellVPadding,
                                      width: columnWidths[column],
                                      height: rowHeights[rowIndex])
                    cell.draw(with: rect, options: drawingOptions, context: nil)
                }
            }
            return true
        }
    }

    // MARK: Measuring

    /// Width of the cell on one line. `size()` would add up the lines of a
    /// cell broken by `<br>` instead of taking the widest.
    private static func naturalWidth(_ cell: NSAttributedString) -> CGFloat {
        ceil(cell.boundingRect(with: NSSize(width: CGFloat.greatestFiniteMagnitude,
                                            height: CGFloat.greatestFiniteMagnitude),
                               options: drawingOptions).width)
    }

    /// Width of the widest whitespace-separated run, measured run by run: a
    /// too-narrow bounding rect would break inside words and understate it.
    private static func widestUnbreakableSegment(_ cell: NSAttributedString) -> CGFloat {
        let text = cell.string as NSString
        var widest: CGFloat = 0
        var start = -1
        for index in 0...text.length {
            let isBreak = index == text.length
                || Unicode.Scalar(text.character(at: index)).map(CharacterSet.whitespacesAndNewlines.contains) ?? false
            if isBreak {
                if start >= 0 {
                    let run = cell.attributedSubstring(from: NSRange(location: start, length: index - start))
                    widest = max(widest, ceil(run.size().width))
                    start = -1
                }
            } else if start < 0 {
                start = index
            }
        }
        return widest
    }

    private static func cellHeight(_ cell: NSAttributedString, width: CGFloat) -> CGFloat {
        guard cell.length > 0 else { return 0 }
        return ceil(cell.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                                      options: drawingOptions).height)
    }

    private static func withAlignment(_ cell: NSAttributedString,
                                      _ alignment: Table.ColumnAlignment?,
                                      lineHeight: CGFloat) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        switch alignment {
        case .center: paragraph.alignment = .center
        case .right: paragraph.alignment = .right
        default: paragraph.alignment = .left
        }
        paragraph.lineBreakMode = .byWordWrapping
        // A cell of code alone has a shorter line than its neighbours and
        // would sit above them.
        paragraph.minimumLineHeight = lineHeight
        let copy = NSMutableAttributedString(attributedString: cell)
        copy.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: copy.length))
        return copy
    }
}
