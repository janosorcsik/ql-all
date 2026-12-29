import AppKit
import MermaidRender
import Foundation
import Markdown
import UniformTypeIdentifiers

/// No WebKit: a `WKWebView` can't be snapshotted in a thumbnail extension and
/// is too heavy for a short-lived sandboxed XPC service.
///
/// Not main-actor isolated: it only makes model objects (strings, fonts,
/// attachments), never lays out a view, and the Mermaid appearance comes in
/// already resolved.
public enum MarkdownAttributedBuilder {
    public static func build(_ document: Document, theme: Theme, baseURL: URL?) -> NSAttributedString {
        build(document, theme: theme, baseURL: baseURL, diagrams: nil)
    }

    /// Without `diagrams`, a Mermaid block stays source.
    static func build(_ document: Document, theme: Theme, baseURL: URL?,
                      diagrams: DiagramTheme?) -> NSAttributedString {
        let context = Context(theme: theme, baseURL: baseURL, diagrams: diagrams)
        let output = NSMutableAttributedString()
        for child in document.children {
            context.appendBlock(child, to: output, indent: 0)
        }
        context.trimTrailingNewlines(output)
        makeRoomForChips(in: output)
        return output
    }

    /// Kerns the neighbours out by the chip's padding so it doesn't overlap them.
    private static func makeRoomForChips(in output: NSMutableAttributedString) {
        let string = output.string as NSString
        var runs: [NSRange] = []
        output.enumerateAttribute(.qlInlineChip, in: NSRange(location: 0, length: output.length)) { value, range, _ in
            if value != nil, range.length > 0 { runs.append(range) }
        }
        for run in runs {
            guard let font = output.attribute(.font, at: run.location, effectiveRange: nil) as? NSFont else { continue }
            let padding = BlockBackgroundLayoutManager.chipPadding(for: font)
            output.addAttribute(.kern, value: padding, range: NSRange(location: NSMaxRange(run) - 1, length: 1))
            guard run.location > 0 else { continue }
            // Not after a line start or a tab (it ends at its stop regardless).
            let before = string.character(at: run.location - 1)
            if before != 0x0A, before != 0x2028, before != 0x09 {
                output.addAttribute(.kern, value: padding, range: NSRange(location: run.location - 1, length: 1))
            }
        }
    }

    /// The only schemes a link click may leave the preview through; others
    /// (`x-apple.systempreferences:`, custom app schemes) stay text.
    static let webSchemes: Set<String> = ["http", "https", "mailto"]

    /// Parents above the document's folder that images/links may reach, but
    /// never shallower than e.g. `/Users/name/Projects` (no home or volume root).
    private static let fileRootClimb = 2
    private static let fileRootMinimumDepth = 3

    /// The sandbox exception for relative images covers all user files and
    /// volumes; this confines a document to its own project.
    static func fileRoot(for document: URL?) -> String? {
        guard let document, document.isFileURL else { return nil }
        var root = document.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent()
        for _ in 0..<fileRootClimb {
            let parent = root.deletingLastPathComponent()
            // `pathComponents` counts the leading "/" too.
            guard parent.pathComponents.count > fileRootMinimumDepth, parent.path != root.path else { break }
            root = parent
        }
        return root.path.hasSuffix("/") ? root.path : root.path + "/"
    }

    private final class Context {
        let theme: Theme
        let baseURL: URL?
        let diagrams: DiagramTheme?
        /// Trailing slash included. See `fileRoot(for:)`.
        let fileRoot: String?

        let bodySize = Design.TypeSize.reading
        /// Spacing adds up (after + before), so blocks set only `paragraphSpacing`;
        /// headings and code bands are the exceptions.
        var blockGap: CGFloat { Design.Space.m }

        /// CSS `h2 + *`, `hr + *`: no top margin right after those blocks.
        private var suppressTop = false
        private var pendingSuppress = false

        /// CSS-style margin collapsing against the previous block's bottom spacing.
        func collapsedBefore(_ margin: CGFloat, _ output: NSAttributedString) -> CGFloat {
            guard output.length > 0, !suppressTop,
                  let prev = output.attribute(.paragraphStyle, at: lastParagraph(of: output).location,
                                              effectiveRange: nil) as? NSParagraphStyle
            else { return 0 }
            return max(0, margin - prev.paragraphSpacing)
        }

        /// Read the style at its first character: the closing newline is appended
        /// bare, and TextKit takes a paragraph's style from where it starts.
        private func lastParagraph(of output: NSAttributedString) -> NSRange {
            (output.string as NSString).paragraphRange(for: NSRange(location: output.length - 1, length: 0))
        }

        /// Recursion guard; past it the subtree is dropped. Also checks real stack
        /// headroom: a level is several KB in debug and background threads have
        /// 512 KB, and leaves still need room for measuring, decoding, diagrams.
        private var depth = 0
        private static let maxDepth = MarkdownDocument.maxNestingDepth
        private static let minimumStackHeadroom = 128 * 1024

        /// `Int.max` when this frame isn't within the thread's reported bounds.
        private static func stackHeadroom() -> Int {
            let thread = pthread_self()
            // The stack grows down from its address.
            let top = UInt(bitPattern: pthread_get_stackaddr_np(thread))
            let size = UInt(pthread_get_stacksize_np(thread))
            var marker = 0
            let here = withUnsafePointer(to: &marker) { UInt(bitPattern: $0) }
            guard size <= top, here <= top, here >= top - size else { return .max }
            return Int(here - (top - size))
        }

        /// Per-document image limits (pixels decode to ~4 bytes each); past any
        /// of them an image becomes its `🖼 name` placeholder.
        private static let maxImages = 100
        private static let maxImageBytes = 32 * 1024 * 1024
        private static let maxImageBytesTotal = 128 * 1024 * 1024
        private static let maxImagePixelsTotal = 128_000_000
        private var imageCount = 0
        private var imageBytes = 0
        private var imagePixels = 0
        private var images: [String: EPUBImages.Decoded?] = [:]

        /// Diagrams render synchronously, so dozens could stall the panel for
        /// seconds; once the budget is spent, blocks stay highlighted source.
        private var mermaidClock = ContinuousClock()
        private var mermaidSpent: Duration = .zero
        private static let mermaidBudget: Duration = .milliseconds(1500)
        private static let mermaidMaxSourceBytes = 16 * 1024

        /// HTML elements still open across blocks, outermost first.
        private var htmlScopes: [HTMLScope] = []

        /// A list inside a quote or `<details>` still counts as a first list.
        private var listDepth = 0
        private var listNesting: Int {
            listDepth + htmlScopes.count { $0.kind.isList }
        }

        init(theme: Theme, baseURL: URL?, diagrams: DiagramTheme?) {
            self.theme = theme
            self.baseURL = baseURL
            self.diagrams = diagrams
            self.fileRoot = MarkdownAttributedBuilder.fileRoot(for: baseURL)
        }

        private func nested<T>(_ fallback: T, _ body: () -> T) -> T {
            guard depth < Self.maxDepth, Self.stackHeadroom() > Self.minimumStackHeadroom else {
                return fallback
            }
            depth += 1
            defer { depth -= 1 }
            return body()
        }

        // MARK: Blocks

        func appendBlock(_ markup: Markup, to output: NSMutableAttributedString, indent: Int) {
            nested(()) { appendBlockUnguarded(markup, to: output, indent: indent) }
        }

        private func appendBlockUnguarded(_ markup: Markup, to output: NSMutableAttributedString,
                                          indent outer: Int) {
            suppressTop = pendingSuppress
            pendingSuppress = false
            dropStaleScopes()
            if let html = markup as? HTMLBlock {
                appendHTML(html.rawHTML, to: output, indent: outer)
                return
            }
            let indent = outer + htmlIndent
            switch markup {
            case let heading as Heading:
                appendHeading(inline(of: heading, style: headingStyle(heading.level)),
                              level: heading.level, to: output, indent: indent)
            case let paragraph as Paragraph:
                appendParagraph(inline(of: paragraph, style: .body(bodySize)),
                                to: output, indent: indent, spacing: blockGap)
            case let code as CodeBlock:
                append(code: code, to: output, indent: indent)
            case let quote as BlockQuote:
                append(quote: quote, to: output, indent: indent)
            case let list as UnorderedList:
                append(list: list, to: output, indent: indent, ordered: false, start: 1)
            case let list as OrderedList:
                append(list: list, to: output, indent: indent,
                       ordered: true, start: Int(list.startIndex))
            case let table as Markdown.Table:
                append(table: table, to: output, indent: indent)
            case is ThematicBreak:
                appendRule(to: output, indent: indent)
            case let directive as BlockDirective:
                for child in directive.children { appendBlock(child, to: output, indent: indent) }
            default:
                for child in markup.children { appendBlock(child, to: output, indent: indent) }
            }
        }

        /// `level` is 1...6.
        private func headingStyle(_ level: Int) -> InlineStyle {
            let sizes = [Design.TypeSize.h1, Design.TypeSize.h2, Design.TypeSize.h3]
            return InlineStyle(size: sizes[min(level, 3) - 1], weight: .semibold,
                               color: level <= 4 ? NSColor.labelColor : NSColor.secondaryLabelColor)
        }

        private func appendHeading(_ text: NSMutableAttributedString, level: Int,
                                   to output: NSMutableAttributedString, indent: Int) {
            let space = Design.Space.self
            let tops = [0, space.xxl, space.xl, space.l, space.l, space.l]
            let bottoms = [space.m, space.s, space.xs, space.xs, space.xs, space.xs]

            let paragraph = baseParagraph(indent: indent)
            paragraph.paragraphSpacingBefore = collapsedBefore(tops[level - 1], output)
            paragraph.paragraphSpacing = bottoms[level - 1]
            paragraph.lineHeightMultiple = Design.compactLeading
            if level >= 2 { pendingSuppress = true }
            text.addAttribute(.paragraphStyle, value: paragraph,
                              range: NSRange(location: 0, length: text.length))
            output.append(text)
            output.append(NSAttributedString(string: "\n"))
        }

        private func appendParagraph(_ text: NSMutableAttributedString,
                                     to output: NSMutableAttributedString,
                                     indent: Int,
                                     spacing: CGFloat,
                                     hanging: CGFloat = 0) {
            guard text.length > 0 else { return }
            let paragraph = baseParagraph(indent: indent)
            paragraph.headIndent += hanging
            if hanging > 0 {
                paragraph.tabStops = [NSTextTab(textAlignment: .left,
                                                location: paragraph.headIndent)]
                paragraph.defaultTabInterval = 0
            }
            paragraph.paragraphSpacing = spacing
            // The leading multiple scales the whole line, adding a gap above images.
            var hasAttachment = false
            text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, stop in
                if value != nil { hasAttachment = true; stop.pointee = true }
            }
            if hasAttachment {
                paragraph.lineHeightMultiple = 1
                if spacing == blockGap {
                    paragraph.paragraphSpacingBefore = collapsedBefore(Design.Space.xl, output)
                    paragraph.paragraphSpacing = Design.Space.xl
                }
            }
            text.addAttribute(.paragraphStyle, value: paragraph,
                              range: NSRange(location: 0, length: text.length))
            output.append(text)
            output.append(NSAttributedString(string: "\n"))
        }

        private func append(code: CodeBlock, to output: NSMutableAttributedString, indent: Int) {
            append(codeText: code.code.trimmingCharacters(in: .newlines),
                   language: code.language, to: output, indent: indent)
        }

        private func append(codeText: String, language: String?,
                            to output: NSMutableAttributedString, indent: Int) {
            guard !codeText.isEmpty else { return }

            // A Mermaid diagram that fails to render falls through to highlighted source.
            if let language, ["mermaid", "mmd"].contains(language.lowercased()),
               let attachment = mermaidAttachment(for: codeText) {
                appendImageParagraph(attachment, to: output, indent: indent) {
                    $0.paragraphSpacing = blockGap
                    $0.alignment = .center
                }
                return
            }

            // Unique per block, so adjacent blocks aren't merged into one band.
            let blockID = output.length
            let hasTag = language?.isEmpty == false
            if let language, !language.isEmpty {
                let tag = NSMutableAttributedString(string: language.lowercased() + "\n")
                let tagParagraph = baseParagraph(indent: indent, aligned: false)
                tagParagraph.paragraphSpacingBefore = Self.bandPadding + collapsedBefore(Design.Space.l, output)
                tagParagraph.firstLineHeadIndent += Design.Space.m
                tagParagraph.headIndent += Design.Space.m
                tagParagraph.paragraphSpacing = Design.Space.xxs
                tag.addAttributes([
                    .font: Design.mono(Design.TypeSize.ui),
                    .foregroundColor: theme.secondary.nsColor,
                    .backgroundColor: Design.fill,
                    .qlBlockBackground: blockID,
                    .paragraphStyle: tagParagraph,
                ], range: NSRange(location: 0, length: tag.length))
                output.append(tag)
            }

            let block = NSMutableAttributedString(string: codeText + "\n")
            let paragraph = baseParagraph(indent: indent, aligned: false)
            paragraph.firstLineHeadIndent += Design.Space.m
            paragraph.headIndent += Design.Space.m
            // No paragraphSpacing: every line is a paragraph. The gap goes on the last line only.
            paragraph.lineHeightMultiple = Design.codeLeading
            paragraph.lineBreakMode = .byCharWrapping
            block.addAttributes([
                .font: monospace(size: Design.TypeSize.code),
                .foregroundColor: NSColor.labelColor,
                .backgroundColor: Design.fill,
                .qlBlockBackground: blockID,
                .paragraphStyle: paragraph,
            ], range: NSRange(location: 0, length: block.length))

            let ns = block.string as NSString
            let lastLine = ns.lineRange(for: NSRange(location: max(0, ns.length - 1), length: 0))
            if !hasTag {
                edit(block, at: 0, range: ns.lineRange(for: NSRange(location: 0, length: 0))) {
                    $0.paragraphSpacingBefore = Self.bandPadding + collapsedBefore(Design.Space.l, output)
                }
            }
            edit(block, at: lastLine.location, range: lastLine) { $0.paragraphSpacing = Design.Space.l + Self.bandPadding }
            applyHangingIndent(to: block, base: paragraph.firstLineHeadIndent,
                               colours: tokenColours(codeText, language: language, limit: block.length))
            output.append(block)
        }

        /// Wrapped lines continue under their first line's indentation.
        ///
        /// Colours go on in the same top-down pass: each attribute edit shifts
        /// every run after it, so colouring first made this quadratic.
        private func applyHangingIndent(to block: NSMutableAttributedString, base: CGFloat,
                                        colours: [(range: NSRange, colour: NSColor)]) {
            let font = monospace(size: Design.TypeSize.code)
            let charWidth = font.maximumAdvancement.width
            let ns = block.string as NSString
            var location = 0
            var next = 0
            while location < ns.length {
                let line = ns.lineRange(for: NSRange(location: location, length: 0))
                var spaces = 0
                var index = line.location
                while index < NSMaxRange(line) {
                    let unit = ns.character(at: index)
                    if unit == 0x20 { spaces += 1 } else if unit == 0x09 { spaces += 4 } else { break }
                    index += 1
                }
                if spaces > 0 {
                    let hang = min(CGFloat(spaces) * charWidth, Design.readingWidth / 2)
                    edit(block, at: line.location, range: line) { $0.headIndent = base + hang }
                }
                while next < colours.count, colours[next].range.location < NSMaxRange(line) {
                    block.addAttribute(.foregroundColor, value: colours[next].colour,
                                       range: colours[next].range)
                    next += 1
                }
                location = NSMaxRange(line)
            }
        }

        /// In source order. No language guessing: it would colour prose as code.
        private func tokenColours(_ code: String, language: String?,
                                  limit: Int) -> [(range: NSRange, colour: NSColor)] {
            guard let language, !language.isEmpty,
                  let spec = Languages.spec(forLanguageName: language) else { return [] }

            let palette = CodePalette.adaptive
            return SyntaxHighlighter.tokenize(code, spec: spec).compactMap { token -> (range: NSRange, colour: NSColor)? in
                let colour = palette.color(for: token.kind)
                let range = NSRange(location: token.location, length: token.length)
                return NSMaxRange(range) <= limit ? (range, colour) : nil
            }
        }

        private func append(quote: BlockQuote, to output: NSMutableAttributedString, indent: Int) {
            // GitHub alert syntax: `> [!NOTE]` and friends.
            var children = Array(quote.children)
            var alert: Alert?
            if let first = children.first as? Paragraph,
               let found = Self.alert(first) {
                alert = found.kind
                if let rest = found.rest {
                    children[0] = rest
                } else {
                    children.removeFirst()
                }
            }

            let marginTop = collapsedBefore(Design.Space.l, output)
            let start = output.length
            if let alert {
                let font = NSFont.systemFont(ofSize: bodySize, weight: .semibold)
                let tag = NSMutableAttributedString()
                let symbol = NSImage(systemSymbolName: alert.symbol, accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: bodySize, weight: .semibold, scale: .medium)
                        .applying(.init(hierarchicalColor: alert.color)))
                if let symbol {
                    let attachment = NSTextAttachment()
                    attachment.image = symbol
                    attachment.bounds = CGRect(x: 0, y: (font.capHeight - symbol.size.height) / 2,
                                               width: symbol.size.width, height: symbol.size.height)
                    tag.append(NSAttributedString(attachment: attachment))
                    tag.append(NSAttributedString(string: " "))
                }
                tag.append(NSAttributedString(string: alert.title + "\n"))
                let paragraph = baseParagraph(indent: indent + 1)
                paragraph.paragraphSpacing = Design.Space.xs
                tag.addAttributes([
                    .font: font,
                    .foregroundColor: alert.color,
                    .paragraphStyle: paragraph,
                ], range: NSRange(location: 0, length: tag.length))
                output.append(tag)
            }
            for child in children { appendBlock(child, to: output, indent: indent + 1) }
            guard output.length > start else { return }

            func adjust(at index: Int, _ change: (NSMutableParagraphStyle) -> Void) {
                let line = (output.string as NSString).lineRange(for: NSRange(location: index, length: 0))
                edit(output, at: index, range: line, change)
            }
            output.enumerateAttribute(.foregroundColor,
                                      in: NSRange(location: start, length: output.length - start)) { value, sub, _ in
                // Code keeps its own ink inside a quote.
                if alert == nil, let color = value as? NSColor, color == NSColor.labelColor,
                   output.attribute(.qlBlockBackground, at: sub.location, effectiveRange: nil) == nil {
                    output.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: sub)
                }
            }
            adjust(at: start) { $0.paragraphSpacingBefore = max($0.paragraphSpacingBefore, marginTop) }
            adjust(at: output.length - 1) { $0.paragraphSpacing = max($0.paragraphSpacing, Design.Space.l) }

            // Curly quotes only if there's text: paragraphs can render to nothing,
            // leaving no character to take the closing quote's style from.
            if alert == nil, children.first is Paragraph, children.last is Paragraph, output.length - start >= 2 {
                func plain(_ at: Int) -> [NSAttributedString.Key: Any] {
                    var attrs = output.attributes(at: at, effectiveRange: nil)
                    attrs[.backgroundColor] = nil
                    attrs[.qlInlineChip] = nil
                    attrs[.link] = nil
                    attrs[.attachment] = nil
                    return attrs
                }
                output.insert(NSAttributedString(string: "\u{201D}", attributes: plain(output.length - 2)),
                              at: output.length - 1)
                output.insert(NSAttributedString(string: "\u{201C}", attributes: plain(start)), at: start)
            }

            // Nested quotes add their own level to the same run.
            let whole = NSRange(location: start, length: output.length - start)
            output.enumerateAttribute(.qlBlockquoteLevels, in: whole) { value, subrange, _ in
                let levels = (value as? [Int] ?? []) + [indent]
                output.addAttribute(.qlBlockquoteLevels, value: levels, range: subrange)
            }
            if let alert { output.addAttribute(.qlQuoteTint, value: alert.color, range: whole) }

            output.enumerateAttribute(.font, in: whole) { value, subrange, _ in
                guard alert == nil, let font = value as? NSFont,
                      !font.fontDescriptor.symbolicTraits.contains(.monoSpace) else { return }
                output.addAttribute(.font, value: font.adding(.italic), range: subrange)
            }
        }

        private func append(list: Markup, to output: NSMutableAttributedString,
                            indent: Int, ordered: Bool, start: Int) {
            listDepth += 1
            defer { listDepth -= 1 }
            var number = start
            for child in list.children {
                guard let item = child as? ListItem else { continue }

                let marker: String
                if let checkbox = item.checkbox {
                    marker = checkbox == .checked ? "☑︎\t" : "☐\t"
                } else if ordered {
                    marker = "\(number).\t"
                    number += 1
                } else {
                    marker = listNesting % 2 == 1 ? "•\t" : "◦\t"
                }

                // Marker joins the first paragraph so wrapped lines hang under the text.
                var children = Array(item.children)
                let head = NSMutableAttributedString(string: marker, attributes: [
                    .font: NSFont.systemFont(ofSize: bodySize),
                    .foregroundColor: ordered || item.checkbox != nil
                        ? NSColor.secondaryLabelColor : NSColor.tertiaryLabelColor,
                ])
                if let first = children.first as? Paragraph {
                    head.append(inline(of: first, style: .body(bodySize)))
                    children.removeFirst()
                }
                appendParagraph(head, to: output, indent: indent,
                                spacing: children.isEmpty ? Design.Space.xs : Design.Space.s, hanging: Design.indent)

                for rest in children { appendBlock(rest, to: output, indent: indent + 1) }
                // A tag left open in one item does not reach into the next.
                dropStaleScopes()
            }
            closeList(in: output, isNested: indent > 0)
        }

        /// Keeps a larger gap if the last block (code band, table) already has one.
        private func closeList(in output: NSMutableAttributedString, isNested: Bool) {
            guard output.length > 0 else { return }
            let last = lastParagraph(of: output)
            edit(output, at: last.location, range: last) {
                $0.paragraphSpacing = max($0.paragraphSpacing, isNested ? Design.Space.s : blockGap)
            }
        }

        /// Tables that don't fit as an image are shown as source.
        private func append(table: Markdown.Table, to output: NSMutableAttributedString, indent: Int) {
            guard let attachment = tableAttachment(for: table, indent: indent) else {
                append(codeText: Self.source(of: table), language: nil, to: output, indent: indent)
                return
            }
            append(tableImage: attachment, to: output, indent: indent)
        }

        /// Bounded, unlike `format()`, which pads every cell to its column's
        /// widest and can run to hundreds of MB.
        private static func source(of table: Markdown.Table) -> String {
            let cellLimit = 80
            func row(_ cells: some Sequence<Markdown.Table.Cell>) -> String {
                let texts = cells.prefix(maxTableColumns).map { cell -> String in
                    let text = cell.plainText.replacingOccurrences(of: "|", with: "\\|")
                    return text.count > cellLimit ? String(text.prefix(cellLimit)) + "…" : text
                }
                return "| " + texts.joined(separator: " | ") + " |"
            }
            let head = Array(table.head.cells)
            var lines = [row(head), "|" + String(repeating: " --- |", count: min(head.count, maxTableColumns))]
            let rows = Array(table.body.rows)
            lines += rows.prefix(maxTableRows).map { row($0.cells) }
            if rows.count > maxTableRows {
                lines.append("… \(Human.count(rows.count - maxTableRows, "more row")) not shown")
            }
            return lines.joined(separator: "\n")
        }

        private func append(tableImage attachment: NSTextAttachment,
                            to output: NSMutableAttributedString, indent: Int) {
            appendImageParagraph(attachment, to: output, indent: indent) {
                $0.paragraphSpacingBefore = collapsedBefore(Design.Space.xl, output)
                $0.paragraphSpacing = Design.Space.xl
                // The leading multiple would scale the image's line too.
                $0.lineHeightMultiple = 1
            }
        }

        private func appendImageParagraph(_ attachment: NSTextAttachment,
                                          to output: NSMutableAttributedString, indent: Int,
                                          style: (NSMutableParagraphStyle) -> Void) {
            let paragraph = baseParagraph(indent: indent)
            style(paragraph)
            let run = NSMutableAttributedString(attachment: attachment)
            run.addAttribute(.paragraphStyle, value: paragraph,
                             range: NSRange(location: 0, length: run.length))
            output.append(run)
            output.append(NSAttributedString(string: "\n"))
        }

        private func edit(_ text: NSMutableAttributedString, at index: Int, range: NSRange,
                          _ change: (NSMutableParagraphStyle) -> Void) {
            guard let style = (text.attribute(.paragraphStyle, at: index, effectiveRange: nil)
                               as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
            else { return }
            change(style)
            text.addAttribute(.paragraphStyle, value: style, range: range)
        }

        private var tableHeaderStyle: InlineStyle {
            InlineStyle(size: Design.TypeSize.code, weight: .semibold, color: NSColor.labelColor)
        }

        private var tableBodyStyle: InlineStyle {
            InlineStyle(size: Design.TypeSize.code, weight: .regular, color: NSColor.labelColor)
        }

        private func tableAttachment(for table: Markdown.Table, indent: Int) -> NSTextAttachment? {
            let bodyRows = Array(table.body.rows.prefix(Self.maxImageTableRows + 1))
            guard bodyRows.count <= Self.maxImageTableRows else { return nil }

            let header = Array(table.head.cells)
            let body = bodyRows.map { Array($0.cells) }
            let columns = max(header.count, body.map(\.count).max() ?? 0)
            guard columns > 0, columns <= Self.maxTableColumns else { return nil }

            func render(_ cells: [Markdown.Table.Cell], _ style: InlineStyle) -> [NSAttributedString] {
                cells.prefix(columns).map { Self.tableCell(inline(of: $0, style: style)) }
            }
            let rows = [render(header, tableHeaderStyle)] + body.map { render($0, tableBodyStyle) }
            return tableAttachment(rows: rows, columns: columns,
                                   alignments: Array(table.columnAlignments), indent: indent)
        }

        /// `rows[0]` is the header. Short rows and alignments are padded to `columns`.
        private func tableAttachment(rows: [[NSAttributedString]], columns: Int,
                                     alignments: [Markdown.Table.ColumnAlignment?],
                                     indent: Int) -> NSTextAttachment? {
            let rows = rows.map { row in
                Array(row.prefix(columns)) + Array(repeating: NSAttributedString(), count: max(0, columns - row.count))
            }
            var alignments = Array(alignments.prefix(columns))
            alignments += Array(repeating: nil, count: columns - alignments.count)

            let font = NSFont.systemFont(ofSize: Design.TypeSize.code)
            guard let image = MarkdownTableImage.render(
                rows: rows, alignments: alignments,
                availableWidth: Design.readingWidth - CGFloat(indent) * Design.indent,
                lineHeight: Design.lineHeight(of: font)
            ) else { return nil }

            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = CGRect(origin: .zero, size: image.size)
            return attachment
        }

        /// Links are stripped: nothing inside an image is clickable.
        private static func tableCell(_ text: NSMutableAttributedString) -> NSAttributedString {
            let whole = NSRange(location: 0, length: text.length)
            text.removeAttribute(.link, range: whole)
            text.removeAttribute(.toolTip, range: whole)
            // Cells are drawn without the layout manager that paints chips.
            text.enumerateAttribute(.qlInlineChip, in: whole) { value, range, _ in
                guard let color = value as? NSColor else { return }
                text.addAttribute(.backgroundColor, value: color, range: range)
            }
            text.removeAttribute(.qlInlineChip, range: whole)
            if text.length > Self.maxCellCharacters {
                let cut = (text.string as NSString)
                    .rangeOfComposedCharacterSequence(at: Self.maxCellCharacters).location
                let tail = NSRange(location: cut, length: text.length - cut)
                text.replaceCharacters(in: tail, with: "…")
            }
            return text
        }

        private static let maxTableRows = 2_000
        private static let maxImageTableRows = 300
        private static let maxTableColumns = 24
        private static let maxCellCharacters = 500

        /// Matches the layout manager's band padding.
        private static let bandPadding = Design.Space.s

        private func appendRule(to output: NSMutableAttributedString, indent: Int) {
            let rule = NSMutableAttributedString(string: " \n")
            let paragraph = baseParagraph(indent: indent)
            paragraph.paragraphSpacingBefore = collapsedBefore(Design.Space.l, output)
            paragraph.paragraphSpacing = Design.Space.l
            paragraph.lineHeightMultiple = 1
            pendingSuppress = true
            rule.addAttributes([
                .font: NSFont.systemFont(ofSize: Design.TypeSize.ui),
                .paragraphStyle: paragraph,
                .qlRule: true,
            ], range: NSRange(location: 0, length: rule.length))
            output.append(rule)
        }

        // MARK: Inlines

        func inline(of markup: Markup, style: InlineStyle) -> NSMutableAttributedString {
            let output = NSMutableAttributedString()
            nested(()) {
                // `a <b>c</b> d` arrives as five siblings, so tag state outlives its node.
                var html = HTMLInline(style: style)
                var followsTag = false
                for child in markup.children {
                    if let tag = child as? InlineHTML {
                        for token in MarkdownHTML.tokens(tag.rawHTML) {
                            _ = appendInline(token, to: output, state: &html)
                        }
                        followsTag = true
                        continue
                    }
                    let piece = renderInline(child, style: html.style)
                    // `a <!-- note --> b` must not keep both of its spaces.
                    if followsTag, child is Text, Self.endsInBlank(output),
                       let trimmed = piece.mutableCopy() as? NSMutableAttributedString {
                        var spaces = 0
                        while spaces < trimmed.length, trimmed.mutableString.character(at: spaces) == 0x20 {
                            spaces += 1
                        }
                        trimmed.deleteCharacters(in: NSRange(location: 0, length: spaces))
                        output.append(trimmed)
                    } else {
                        output.append(piece)
                    }
                    followsTag = false
                }
            }
            return output
        }

        private func renderInline(_ markup: Markup, style: InlineStyle) -> NSAttributedString {
            switch markup {
            case let text as Markdown.Text:
                return NSAttributedString(string: text.string, attributes: attributes(for: style))
            case is SoftBreak:
                return NSAttributedString(string: " ", attributes: attributes(for: style))
            case is LineBreak:
                return NSAttributedString(string: "\u{2028}", attributes: attributes(for: style))
            case let code as InlineCode:
                var inner = style
                inner.isMono = true
                return NSAttributedString(string: code.code, attributes: attributes(for: inner))
            case let emphasis as Emphasis:
                return inline(of: emphasis, style: style.italic())
            case let strong as Strong:
                return inline(of: strong, style: style.bolder())
            case let strike as Strikethrough:
                let output = inline(of: strike, style: style)
                output.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue,
                                    range: NSRange(location: 0, length: output.length))
                return output
            case let link as Link:
                var linked = style
                linked.color = NSColor.linkColor
                let output = inline(of: link, style: linked)
                output.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue,
                                    range: NSRange(location: 0, length: output.length))
                if let destination = link.destination, let url = linkTarget(destination) {
                    let whole = NSRange(location: 0, length: output.length)
                    output.addAttribute(.link, value: url, range: whole)
                    // No status bar here, so the tooltip shows where the click goes.
                    output.addAttribute(.toolTip, value: url.absoluteString, range: whole)
                }
                return output
            case let image as Image:
                return self.image(source: image.source, label: image.plainText, style: style)
            case let symbol as SymbolLink:
                var attributes = attributes(for: style)
                attributes[.font] = monospace(size: style.size * Design.TypeSize.code / Design.TypeSize.reading)
                return NSAttributedString(string: symbol.destination ?? "", attributes: attributes)
            default:
                return inline(of: markup, style: style)
            }
        }

        private func attributes(for style: InlineStyle) -> [NSAttributedString.Key: Any] {
            var font: NSFont
            if style.isMono {
                let size = style.size * Design.TypeSize.code / Design.TypeSize.reading
                font = style.weight.rawValue >= NSFont.Weight.semibold.rawValue
                    ? monospaceBold(size: size) : monospace(size: size)
            } else {
                font = NSFont.systemFont(ofSize: style.size, weight: style.weight)
            }
            if style.isItalic {
                font = font.adding(.italic)
            }
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: style.color]
            if style.isUnderlined { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if style.isStruck { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if style.isMono {
                attributes[.qlInlineChip] = Design.fill
            } else if style.isMarked {
                attributes[.backgroundColor] = NSColor.findHighlightColor
            }
            if style.baseline != 0 { attributes[.baselineOffset] = style.baseline }
            if let link = style.link {
                attributes[.link] = link
                attributes[.toolTip] = link.absoluteString
            }
            return attributes
        }

        // MARK: HTML

        /// Past either limit a tag is ignored and its content kept.
        private static let maxHTMLScopes = 64
        private static let maxInlineTags = 32

        /// An open block-level element. Opened and closed by different blocks,
        /// with Markdown in between, so it can't live on the call stack.
        private struct HTMLScope {
            enum Kind: Equatable {
                case container, details, summary, heading(Int), list(ordered: Bool), item, term, definition, quote

                var indents: Bool {
                    switch self {
                    case .details, .list, .definition, .quote: true
                    default: false
                    }
                }

                var isList: Bool {
                    if case .list = self { true } else { false }
                }

                /// One-line elements, never left open for the Markdown that follows.
                var endsWithItsBlock: Bool {
                    switch self {
                    case .heading, .summary, .term: true
                    default: false
                    }
                }
            }

            let name: String
            let kind: Kind
            /// Only blocks at this `Context.depth` are its content or may close it.
            let depth: Int
            var alignment: NSTextAlignment?
            var counter = 1
            var needsMarker = false
            var hasContent = false
        }

        private struct HTMLInline {
            var style: InlineStyle
            var open: [(name: String, outer: InlineStyle)] = []
        }

        private struct HTMLTable {
            struct Cell {
                let text: NSAttributedString
                let alignment: NSTextAlignment?
            }

            var rows: [[Cell]] = []
            var rowIsOpen = false
            var inCell = false
            var cellIsHeader = false
            var cellAlignment: NSTextAlignment?
            /// Nested tables; their text joins the cell.
            var nested = 0
        }

        private static func scopeKind(_ name: String) -> HTMLScope.Kind? {
            switch name {
            case "div", "p", "center", "section", "article", "header", "footer", "main", "nav",
                 "aside", "figure", "figcaption", "address", "form", "fieldset", "dl":
                return .container
            case "details": return .details
            case "summary": return .summary
            case "h1", "h2", "h3", "h4", "h5", "h6": return .heading(Int(name.dropFirst()) ?? 1)
            case "ul", "menu": return .list(ordered: false)
            case "ol": return .list(ordered: true)
            case "li": return .item
            case "dt": return .term
            case "dd": return .definition
            case "blockquote": return .quote
            default: return nil
            }
        }

        /// A `<div>` left open in a list item must not reach past the list.
        private func dropStaleScopes() {
            guard !htmlScopes.isEmpty else { return }
            htmlScopes.removeAll { $0.depth > depth }
        }

        private var htmlIndent: Int {
            htmlScopes.reduce(0) { $0 + ($1.depth == depth && $1.kind.indents ? 1 : 0) }
        }

        private var htmlAlignment: NSTextAlignment? {
            htmlScopes.last { $0.alignment != nil }?.alignment
        }

        /// Unclosed elements stay open for following blocks. Not a browser:
        /// `align` and image sizes are honoured, CSS is not, unknown tags are
        /// dropped with their content kept.
        private func appendHTML(_ raw: String, to output: NSMutableAttributedString, indent: Int) {
            let tokens = MarkdownHTML.tokens(raw)
            let suppressedOnEntry = suppressTop
            var index = 0
            var emitted = false
            var pending = NSMutableAttributedString()
            var table: HTMLTable?
            var inline = HTMLInline(style: .body(bodySize))

            func inList() -> Bool {
                htmlScopes.contains { $0.depth == depth && $0.kind.isList }
            }

            var top: HTMLScope? {
                htmlScopes.last.flatMap { $0.depth == depth ? $0 : nil }
            }

            func baseStyle() -> InlineStyle {
                if let table, table.inCell {
                    return table.cellIsHeader ? tableHeaderStyle : tableBodyStyle
                }
                switch top?.kind {
                case .heading(let level): return headingStyle(level)
                case .summary, .term: return InlineStyle(size: bodySize, weight: .semibold, color: NSColor.labelColor)
                default: return .body(bodySize)
                }
            }

            /// Each block after the first counts as the next block for `h2 + *`.
            func begin() {
                if emitted {
                    suppressTop = pendingSuppress
                    pendingSuppress = false
                }
                emitted = true
            }

            /// Looks out through a `<p>` or `<div>` inside the item.
            func itemAwaitingMarker() -> Int? {
                var candidate = htmlScopes.count - 1
                while candidate >= 0, htmlScopes[candidate].depth == depth {
                    switch htmlScopes[candidate].kind {
                    case .item: return htmlScopes[candidate].needsMarker ? candidate : nil
                    case .container: candidate -= 1
                    default: return nil
                    }
                }
                return nil
            }

            func emit(_ text: NSMutableAttributedString) {
                let level = indent + htmlIndent
                if let item = itemAwaitingMarker() {
                    let list = htmlScopes[..<item].lastIndex { $0.depth == depth && $0.kind.isList }
                    let marker: String
                    let colour: NSColor
                    if let list, htmlScopes[list].kind == .list(ordered: true) {
                        marker = "\(htmlScopes[list].counter).\t"
                        htmlScopes[list].counter &+= 1
                        colour = NSColor.secondaryLabelColor
                    } else {
                        marker = listNesting % 2 == 1 ? "•\t" : "◦\t"
                        colour = NSColor.tertiaryLabelColor
                    }
                    htmlScopes[item].needsMarker = false
                    for position in htmlScopes.indices
                    where htmlScopes[position].depth == depth && htmlScopes[position].kind.isList {
                        htmlScopes[position].hasContent = true
                    }
                    let head = NSMutableAttributedString(string: marker, attributes: [
                        .font: NSFont.systemFont(ofSize: bodySize),
                        .foregroundColor: colour,
                    ])
                    head.append(text)
                    // Bullets hang out into the list's own indent level.
                    appendParagraph(head, to: output, indent: list == nil ? level : level - 1,
                                    spacing: Design.Space.xs, hanging: Design.indent)
                    return
                }
                switch top?.kind {
                case .heading(let number):
                    appendHeading(text, level: number, to: output, indent: level)
                case .summary:
                    text.insert(NSAttributedString(string: "▾ ", attributes: attributes(for: baseStyle())), at: 0)
                    let isInDetails = htmlScopes.contains { $0.depth == depth && $0.kind == .details }
                    appendParagraph(text, to: output, indent: isInDetails ? level - 1 : level, spacing: Design.Space.s)
                case .term:
                    appendParagraph(text, to: output, indent: level, spacing: Design.Space.xxs)
                default:
                    appendParagraph(text, to: output, indent: level,
                                    spacing: inList() ? Design.Space.xs : blockGap)
                }
            }

            func flush() {
                let text = pending
                pending = NSMutableAttributedString()
                inline = HTMLInline(style: baseStyle())
                Self.trimBlanks(text)
                guard text.length > 0 else { return }
                begin()
                emit(text)
            }

            func pop(from position: Int) {
                let closed = Array(htmlScopes[position...])
                htmlScopes.removeSubrange(position...)
                for scope in closed.reversed() where scope.kind.isList && scope.hasContent {
                    closeList(in: output,
                              isNested: inList())
                }
            }

            /// The end tags HTML lets an author leave out.
            func closeImplied(by name: String) {
                if top?.name == "p" { pop(from: htmlScopes.count - 1) }
                let closes: (HTMLScope.Kind) -> Bool
                switch name {
                case "li": closes = { $0 == .item }
                case "dt", "dd": closes = { $0 == .term || $0 == .definition }
                default: return
                }
                var candidate = htmlScopes.count - 1
                while candidate >= 0, htmlScopes[candidate].depth == depth {
                    let scope = htmlScopes[candidate]
                    if closes(scope.kind) {
                        pop(from: candidate)
                        return
                    }
                    if scope.kind.isList || scope.name == "dl" { return }
                    candidate -= 1
                }
            }

            /// A block-level tag inside a table cell is a line break there.
            func breakLine() {
                guard pending.length > 0,
                      pending.mutableString.character(at: pending.length - 1) != 0x2028 else { return }
                pending.append(NSAttributedString(string: "\u{2028}", attributes: attributes(for: inline.style)))
            }

            func finishCell() {
                guard var current = table, current.inCell else { return }
                let text = pending
                pending = NSMutableAttributedString()
                Self.trimBlanks(text)
                if let last = current.rows.indices.last, current.rows[last].count < Self.maxTableColumns {
                    current.rows[last].append(.init(text: text, alignment: current.cellAlignment))
                }
                current.inCell = false
                table = current
                inline = HTMLInline(style: baseStyle())
            }

            func startRow() {
                guard var current = table else { return }
                current.rowIsOpen = true
                if current.rows.count < Self.maxTableRows { current.rows.append([]) }
                table = current
            }

            func emitTable() {
                guard let finished = table else { return }
                table = nil
                inline = HTMLInline(style: baseStyle())
                let rows = finished.rows.filter { !$0.isEmpty }
                let columns = rows.map(\.count).max() ?? 0
                guard columns > 0 else { return }
                let level = indent + htmlIndent

                func hasImage(_ cell: HTMLTable.Cell) -> Bool {
                    cell.text.containsAttachments(in: NSRange(location: 0, length: cell.text.length))
                }
                // Images can't go inside a table image; such tables are layouts anyway.
                if rows.count <= Self.maxImageTableRows + 1, !rows.contains(where: { $0.contains(where: hasImage) }) {
                    let cells = rows.map { row in
                        row.map { Self.tableCell(NSMutableAttributedString(attributedString: $0.text)) }
                    }
                    let alignments = rows[0].map { cell -> Markdown.Table.ColumnAlignment? in
                        switch cell.alignment {
                        case .center: .center
                        case .right: .right
                        case .left: .left
                        default: nil
                        }
                    }
                    if let attachment = tableAttachment(rows: cells, columns: columns,
                                                        alignments: alignments, indent: level) {
                        begin()
                        append(tableImage: attachment, to: output, indent: level)
                        return
                    }
                }
                // Fallback: image cells side by side, text cells stacked.
                for row in rows {
                    let cells = row.filter { $0.text.length > 0 }
                    guard !cells.isEmpty else { continue }
                    if cells.contains(where: hasImage) {
                        let line = NSMutableAttributedString()
                        for cell in cells {
                            if line.length > 0 { line.append(NSAttributedString(string: "\u{2003}")) }
                            line.append(cell.text)
                        }
                        begin()
                        appendParagraph(line, to: output, indent: level, spacing: blockGap)
                    } else {
                        for (position, cell) in cells.enumerated() {
                            begin()
                            appendParagraph(NSMutableAttributedString(attributedString: cell.text),
                                            to: output, indent: level,
                                            spacing: position == cells.count - 1 ? blockGap : Design.Space.xxs)
                        }
                    }
                }
            }

            func appendPreformatted() {
                var code = ""
                var language: String?
                collecting: while index < tokens.count {
                    let token = tokens[index]
                    index += 1
                    switch token {
                    case .text(let text):
                        code += text
                    case .open(let tag):
                        if tag.name == "br" { code += "\n" }
                        if tag.name == "code", language == nil {
                            language = tag.attributes["class"]?.split(separator: " ")
                                .first { $0.hasPrefix("language-") }
                                .map { String($0.dropFirst("language-".count)) }
                        }
                    case .close(let name):
                        if name == "pre" { break collecting }
                    }
                }
                code = code.trimmingCharacters(in: .newlines)
                guard !code.isEmpty else { return }
                begin()
                append(codeText: code, language: language, to: output, indent: indent + htmlIndent)
            }

            func openTablePart(_ tag: MarkdownHTML.Tag) -> Bool {
                switch tag.name {
                case "table":
                    if table == nil {
                        flush()
                        table = HTMLTable()
                    } else {
                        table?.nested += 1
                        breakLine()
                    }
                case "tr", "td", "th":
                    if table == nil {
                        flush()
                        table = HTMLTable()
                    }
                    if let nested = table?.nested, nested > 0 {
                        if tag.name == "tr" { breakLine() } else if pending.length > 0 {
                            _ = appendInline(.text(" "), to: pending, state: &inline)
                        }
                        break
                    }
                    finishCell()
                    if tag.name == "tr" {
                        startRow()
                    } else {
                        if table?.rowIsOpen != true { startRow() }
                        table?.inCell = true
                        table?.cellIsHeader = tag.name == "th"
                        table?.cellAlignment = MarkdownHTML.alignment(of: tag)
                        inline = HTMLInline(style: baseStyle())
                    }
                case "thead", "tbody", "tfoot", "caption", "colgroup":
                    break
                default:
                    return false
                }
                return true
            }

            func closeTablePart(_ name: String) -> Bool {
                switch name {
                case "table":
                    guard let current = table else { break }
                    if current.nested > 0 {
                        table?.nested -= 1
                    } else {
                        finishCell()
                        emitTable()
                    }
                case "tr", "td", "th":
                    guard let current = table, current.nested == 0 else { break }
                    finishCell()
                    if name == "tr" { table?.rowIsOpen = false }
                case "thead", "tbody", "tfoot", "caption", "colgroup":
                    break
                default:
                    return false
                }
                return true
            }

            func open(_ tag: MarkdownHTML.Tag) {
                if openTablePart(tag) { return }
                if let table, !table.inCell { return }
                let isInCell = table != nil

                if tag.name == "hr" {
                    if isInCell {
                        breakLine()
                    } else {
                        flush()
                        begin()
                        appendRule(to: output, indent: indent + htmlIndent)
                    }
                } else if tag.name == "pre", !isInCell {
                    flush()
                    appendPreformatted()
                } else if let kind = Self.scopeKind(tag.name) {
                    if isInCell {
                        breakLine()
                        return
                    }
                    flush()
                    closeImplied(by: tag.name)
                    guard htmlScopes.count < Self.maxHTMLScopes else { return }
                    var scope = HTMLScope(name: tag.name, kind: kind, depth: depth)
                    scope.alignment = MarkdownHTML.alignment(of: tag)
                    scope.needsMarker = kind == .item
                    if kind == .list(ordered: true), let start = tag.attributes["start"].flatMap({ Int($0) }) {
                        scope.counter = start
                    }
                    htmlScopes.append(scope)
                    inline = HTMLInline(style: baseStyle())
                } else {
                    _ = appendInline(.open(tag), to: pending, state: &inline)
                }
            }

            func close(_ name: String) {
                if closeTablePart(name) { return }
                if let table, !table.inCell { return }
                if appendInline(.close(name), to: pending, state: &inline) { return }
                guard name == "pre" || Self.scopeKind(name) != nil else { return }
                if table != nil {
                    breakLine()
                    return
                }
                flush()
                if let position = htmlScopes.lastIndex(where: { $0.name == name && $0.depth == depth }) {
                    pop(from: position)
                }
                inline = HTMLInline(style: baseStyle())
            }

            inline = HTMLInline(style: baseStyle())
            while index < tokens.count {
                let token = tokens[index]
                index += 1
                switch token {
                case .text:
                    if let table, !table.inCell { continue }
                    _ = appendInline(token, to: pending, state: &inline)
                case .open(let tag):
                    open(tag)
                case .close(let name):
                    close(name)
                }
            }

            if table != nil {
                finishCell()
                emitTable()
            } else {
                flush()
            }
            htmlScopes.removeAll { $0.depth == depth && $0.kind.endsWithItsBlock }
            // An empty block (e.g. a comment) doesn't consume the heading's suppression.
            if !emitted { pendingSuppress = suppressedOnEntry }
        }

        /// `false` for tags that aren't purely inline; the caller handles or drops them.
        private func appendInline(_ token: MarkdownHTML.Token, to output: NSMutableAttributedString,
                                  state: inout HTMLInline) -> Bool {
            switch token {
            case .text(let string):
                var text = MarkdownHTML.collapsingWhitespace(string)
                if text.hasPrefix(" "), Self.endsInBlank(output) { text.removeFirst() }
                if !text.isEmpty {
                    output.append(NSAttributedString(string: text, attributes: attributes(for: state.style)))
                }
                return true
            case .open(let tag):
                if let leaf = htmlLeaf(tag, style: state.style) {
                    output.append(leaf)
                    return true
                }
                guard let style = htmlStyle(tag, over: state.style) else { return false }
                if state.open.count < Self.maxInlineTags {
                    state.open.append((tag.name, state.style))
                    state.style = style
                }
                return true
            case .close(let name):
                guard let position = state.open.lastIndex(where: { $0.name == name }) else { return false }
                state.style = state.open[position].outer
                state.open.removeSubrange(position...)
                return true
            }
        }

        /// `nil` when `tag` isn't a void element.
        private func htmlLeaf(_ tag: MarkdownHTML.Tag, style: InlineStyle) -> NSAttributedString? {
            switch tag.name {
            case "br":
                return NSAttributedString(string: "\u{2028}", attributes: attributes(for: style))
            case "img":
                return image(source: tag.attributes["src"], label: tag.attributes["alt"] ?? "",
                             width: tag.attributes["width"], height: tag.attributes["height"], style: style)
            case "input":
                guard tag.attributes["type"]?.lowercased() == "checkbox" else { return NSAttributedString() }
                var attributes = attributes(for: style)
                attributes[.foregroundColor] = NSColor.secondaryLabelColor
                return NSAttributedString(string: tag.attributes["checked"] != nil ? "☑︎ " : "☐ ",
                                          attributes: attributes)
            case "wbr", "source", "track", "link", "meta", "col", "area", "param":
                return NSAttributedString()
            default:
                return nil
            }
        }

        /// `nil` for a tag that says nothing about text.
        private func htmlStyle(_ tag: MarkdownHTML.Tag, over style: InlineStyle) -> InlineStyle? {
            var inner = style
            switch tag.name {
            case "b", "strong":
                inner = style.bolder()
            case "i", "em", "cite", "var", "dfn":
                inner.isItalic = true
            case "u", "ins":
                inner.isUnderlined = true
            case "s", "del", "strike":
                inner.isStruck = true
            case "code", "tt", "samp":
                inner = style
                inner.isMono = true
            case "kbd":
                inner.isMono = true
            case "mark":
                inner.isMarked = true
            case "sub":
                inner.size = max(6, style.size * 0.75)
                inner.baseline = style.baseline - style.size * 0.15
            case "sup":
                inner.size = max(6, style.size * 0.75)
                inner.baseline = style.baseline + style.size * 0.35
            case "small":
                inner.size = max(6, style.size * 0.85)
            case "big":
                inner.size = min(72, style.size * 1.15)
            case "a":
                // `<a name="top">` marks a place and links nowhere.
                guard let destination = tag.attributes["href"] else { break }
                inner.color = NSColor.linkColor
                inner.isUnderlined = true
                inner.link = linkTarget(destination)
            case "span", "font", "abbr", "time", "q", "label", "bdi", "bdo", "nobr", "acronym", "data", "ruby":
                break
            default:
                return nil
            }
            return inner
        }

        private static func isBlank(_ unit: unichar) -> Bool {
            unit == 0x20 || unit == 0x2028
        }

        private static func endsInBlank(_ text: NSMutableAttributedString) -> Bool {
            text.length == 0 || isBlank(text.mutableString.character(at: text.length - 1))
        }

        private static func trimBlanks(_ text: NSMutableAttributedString) {
            let string = text.mutableString
            var end = string.length
            while end > 0, isBlank(string.character(at: end - 1)) { end -= 1 }
            text.deleteCharacters(in: NSRange(location: end, length: string.length - end))
            var start = 0
            while start < string.length, isBlank(string.character(at: start)) { start += 1 }
            text.deleteCharacters(in: NSRange(location: 0, length: start))
        }

        // MARK: Helpers

        /// `aligned: false` for code and tables, which ignore HTML alignment.
        private func baseParagraph(indent: Int, aligned: Bool = true) -> NSMutableParagraphStyle {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineHeightMultiple = Design.readingLeading
            let inset = CGFloat(indent) * Design.indent
            paragraph.firstLineHeadIndent = inset
            paragraph.headIndent = inset
            if aligned, let alignment = htmlAlignment { paragraph.alignment = alignment }
            return paragraph
        }

        private func monospace(size: CGFloat) -> NSFont { Design.mono(size) }

        private func monospaceBold(size: CGFloat) -> NSFont { Design.mono(size, weight: .semibold) }

        private func resolve(_ destination: String) -> URL? {
            // `#anchor` would resolve to the file itself and open it in an editor.
            guard !destination.hasPrefix("#") else { return nil }
            if let url = URL(string: destination), url.scheme != nil { return url }
            guard let baseURL else { return nil }
            return URL(string: destination, relativeTo: baseURL)?.absoluteURL
        }

        /// Web, or a non-script document/folder inside `fileRoot`: a click on an
        /// untrusted file's link must not run `install.command` or open an app URL.
        private func linkTarget(_ destination: String) -> URL? {
            guard let url = resolve(destination) else { return nil }
            if let scheme = url.scheme?.lowercased(), MarkdownAttributedBuilder.webSchemes.contains(scheme) {
                return url
            }
            guard let file = confined(url),
                  let type = try? file.resourceValues(forKeys: [.contentTypeKey]).contentType,
                  type.conforms(to: .folder) || type.conforms(to: .image) || type.conforms(to: .pdf)
                    || (type.conforms(to: .text) && !type.conforms(to: .script))
            else { return nil }
            return file
        }

        /// Symlinks and `..` resolved before the `fileRoot` check.
        private func confined(_ url: URL) -> URL? {
            guard url.isFileURL, let fileRoot else { return nil }
            let file = URL(fileURLWithPath: url.path).resolvingSymlinksInPath().standardizedFileURL
            return file.path.hasPrefix(fileRoot) ? file : nil
        }

        func trimTrailingNewlines(_ output: NSMutableAttributedString) {
            let string = output.string as NSString
            var end = string.length
            while end > 0, string.character(at: end - 1) == 0x0A { end -= 1 }
            output.deleteCharacters(in: NSRange(location: end, length: string.length - end))
        }

        // MARK: Alerts

        enum Alert: String, CaseIterable {
            case note, tip, important, warning, caution

            var title: String { rawValue.capitalized }
            var marker: String { "[!\(rawValue.uppercased())]" }
            var symbol: String {
                switch self {
                case .note: "info.circle"
                case .tip: "lightbulb"
                case .important: "exclamationmark.bubble"
                case .warning: "exclamationmark.triangle"
                case .caution: "exclamationmark.octagon"
                }
            }
            var color: NSColor {
                switch self {
                case .note: .systemBlue
                case .tip: .systemGreen
                case .important: .systemPurple
                case .warning: .systemOrange
                case .caution: .systemRed
                }
            }
        }

        /// `rest` is `nil` when the `[!NOTE]` marker was the whole paragraph.
        private static func alert(_ paragraph: Paragraph) -> (kind: Alert, rest: Paragraph?)? {
            guard let text = paragraph.child(at: 0) as? Markdown.Text else { return nil }
            let trimmed = text.string.trimmingCharacters(in: .whitespaces)
            guard let kind = Alert.allCases.first(where: { trimmed.uppercased().hasPrefix($0.marker) })
            else { return nil }
            let remainder = String(trimmed.dropFirst(kind.marker.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)

            var children = Array(paragraph.children)
            if remainder.isEmpty {
                children.removeFirst()
            } else {
                children[0] = Markdown.Text(remainder)
            }
            let survivors = children.compactMap { $0 as? InlineMarkup }
            return (kind, survivors.isEmpty ? nil : Paragraph(survivors))
        }

        // MARK: Images

        /// `width`/`height` come from an `<img>`.
        private func image(source: String?, label: String, width: String? = nil, height: String? = nil,
                           style: InlineStyle) -> NSAttributedString {
            guard let attachment = imageAttachment(source: source) else {
                let name = label.isEmpty
                    ? (source.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "image")
                    : label
                var attributes = attributes(for: style.italic())
                attributes[.foregroundColor] = theme.secondary.nsColor
                return NSAttributedString(string: "🖼 \(name)", attributes: attributes)
            }
            var size = attachment.bounds.size
            if size.width > 0, size.height > 0 {
                let natural = size
                switch (MarkdownHTML.length(width, of: Self.maximumWidth),
                        MarkdownHTML.length(height, of: natural.height)) {
                case let (width?, height?): size = CGSize(width: width, height: height)
                case let (width?, nil): size = CGSize(width: width, height: natural.height * width / natural.width)
                case let (nil, height?): size = CGSize(width: natural.width * height / natural.height, height: height)
                case (nil, nil): break
                }
                size = Self.fit(size, within: Self.maximumWidth)
                size.height = min(size.height, Self.maximumImageHeight)
                attachment.bounds = CGRect(origin: .zero, size: size)
            }
            let run = NSMutableAttributedString(attachment: attachment)
            if let link = style.link {
                run.addAttributes([.link: link, .toolTip: link.absoluteString],
                                  range: NSRange(location: 0, length: run.length))
            }
            return run
        }

        /// Local only: the sandbox has no network entitlement on purpose.
        private func imageAttachment(source: String?) -> NSTextAttachment? {
            guard let source, let url = resolve(source), let file = confined(url) else { return nil }
            let decoded: EPUBImages.Decoded?
            if let known = images[file.path] {
                decoded = known
            } else {
                decoded = loadImage(file)
                images[file.path] = .some(decoded)
            }
            guard let decoded else { return nil }
            let attachment = NSTextAttachment()
            attachment.image = decoded.image
            attachment.bounds = CGRect(origin: .zero, size: decoded.size)
            return attachment
        }

        /// Only regular files with an image extension; ImageIO decodes straight
        /// to display size instead of trusting `NSImage` with the bytes.
        private func loadImage(_ file: URL) -> EPUBImages.Decoded? {
            guard imageCount < Self.maxImages,
                  let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .image),
                  let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize, size > 0,
                  size <= min(Self.maxImageBytes, Self.maxImageBytesTotal - imageBytes),
                  // No more than the size just checked, should the file grow.
                  let data = try? TextFileReader.head(of: file, count: size), !data.isEmpty
            else { return nil }
            imageCount += 1
            imageBytes += data.count
            guard let decoded = EPUBImages.decode(
                data, isVector: type.conforms(to: .svg),
                fitting: CGSize(width: Self.maximumWidth, height: Self.maximumImageHeight),
                usesDPI: true, pixelBudget: Self.maxImagePixelsTotal - imagePixels
            ) else { return nil }
            imagePixels += decoded.pixels
            return decoded
        }

        // MARK: Mermaid

        /// `nil` on any failure (including MermaidKit's 4000 pt canvas guard).
        private func mermaidAttachment(for source: String) -> NSTextAttachment? {
            guard let diagrams,
                  source.utf8.count <= Self.mermaidMaxSourceBytes,
                  mermaidSpent < Self.mermaidBudget
            else { return nil }
            let started = mermaidClock.now
            defer { mermaidSpent += mermaidClock.now - started }

            guard let rendered = MermaidRenderer.image(source: Self.normalise(source),
                                                       theme: diagrams),
                  let cg = rendered.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  // MermaidKit's raster backend leaves the canvas transparent.
                  let opaque = Self.flatten(cg, over: diagrams.canvas)
            else { return nil }

            let pointSize = rendered.size
            let attachment = NSTextAttachment()
            attachment.image = NSImage(cgImage: opaque, size: pointSize)
            // Text attachments never scale down; a wide diagram would be clipped.
            attachment.bounds = CGRect(origin: .zero,
                                       size: Self.fit(pointSize, within: Self.maximumWidth))
            return attachment
        }

        /// Repairs input MermaidKit's parser mishandles:
        /// * CRLF: `CharacterSet.whitespaces` excludes `\r`, so parsing fails.
        /// * trailing `%% comment`: silently drops the edge and its nodes.
        /// * trailing `;` (`graph TD;`, `A-->B;`): parsing fails.
        static func normalise(_ source: String) -> String {
            source
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { line -> String in
                    var text = String(line)
                    if !text.trimmingCharacters(in: .whitespaces).hasPrefix("%%"),
                       let comment = text.range(of: "%%") {
                        text = String(text[..<comment.lowerBound])
                    }
                    text = text.trimmingCharacters(in: .whitespaces)
                    while text.hasSuffix(";") {
                        text = String(text.dropLast()).trimmingCharacters(in: .whitespaces)
                    }
                    return text
                }
                .joined(separator: "\n")
        }

        private static func flatten(_ image: CGImage, over colour: NSColor) -> CGImage? {
            let width = image.width
            let height = image.height
            guard width > 0, height > 0,
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                    data: nil,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  )
            else { return nil }

            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            context.setFillColor(colour.usingColorSpace(.sRGB)?.cgColor ?? NSColor.black.cgColor)
            context.fill(rect)
            context.interpolationQuality = .high
            context.draw(image, in: rect)
            return context.makeImage()
        }

        private static let maximumWidth = Design.readingWidth
        /// Bounds the bitmap one image may decode to.
        private static let maximumImageHeight: CGFloat = 10_000

        private static func fit(_ size: CGSize, within width: CGFloat) -> CGSize {
            guard size.width > width, size.width > 0 else { return size }
            return CGSize(width: width, height: size.height * width / size.width)
        }
    }

    // MARK: Diagram colours

    /// Main actor: resolved against the current appearance, since the diagram
    /// is rasterised once and can't follow later changes.
    @MainActor
    static func diagramTheme(for theme: Theme) -> DiagramTheme {
        // Not a MermaidKit preset: edge labels sit on `canvas`-coloured chips,
        // which show as rectangles unless the canvas matches the page.
        let appearance = NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing()
        let resolve = { (colour: Theme.Color) in appearance.resolving(colour.nsColor) }
        return DiagramTheme(
            ink: resolve(theme.foreground),
            secondaryTextColor: resolve(theme.secondary),
            tertiaryTextColor: resolve(theme.secondary),
            canvas: resolve(theme.background),
            accent: resolve(theme.accent),
            hairline: appearance.resolving(Design.separator),
            prefersDark: appearance.isDark
        )
    }

    // MARK: Inline style

    fileprivate struct InlineStyle {
        var size: CGFloat
        var weight: NSFont.Weight
        var color: NSColor
        var isItalic = false
        var isMono = false
        var isUnderlined = false
        var isStruck = false
        /// `<mark>`.
        var isMarked = false
        var baseline: CGFloat = 0
        /// Set inside an HTML `<a>`; a Markdown link adds its own.
        var link: URL?

        static func body(_ size: CGFloat) -> InlineStyle {
            InlineStyle(size: size, weight: .regular, color: NSColor.labelColor)
        }

        func italic() -> InlineStyle {
            var copy = self
            copy.isItalic = true
            return copy
        }

        func bolder() -> InlineStyle {
            var copy = self
            copy.weight = .semibold
            return copy
        }
    }
}
