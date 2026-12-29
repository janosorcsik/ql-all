import AppKit
import Foundation
internal import libxml2
import Markdown

/// Not `NSAttributedString(html:)`: it uses WebKit, needs the main thread, and fetches remote resources.
/// `XMLParser` first; rejected markup (Mobipocket, `&nbsp;`, unclosed tags) goes through libxml2's
/// HTML parser with networking off; plain text is the last resort.
/// Touches no view or graphics context, so it runs off the main thread.
public enum XHTMLAttributedBuilder {
    /// `svg` is dropped too, except its `image` elements: most covers are wrapped that way.
    private static let ignored: Set<String> = [
        "script", "style", "head", "title", "meta", "link", "svg"
    ]

    /// Without one (Mobipocket) images stay as `[alt]` labels and links stay inert.
    public struct Context: Sendable {
        /// Relative `src` and `href` resolve against its directory.
        public var chapterPath: String
        public var images: [String: Data]
        public var textScale: CGFloat

        public init(chapterPath: String, images: [String: Data] = [:], textScale: CGFloat = 1) {
            self.chapterPath = chapterPath
            self.images = images
            self.textScale = textScale
        }
    }

    /// `anchors` map each `id` to its character offset, for TOC entries like `chapter3.xhtml#section-2`.
    public struct Rendered {
        public let text: NSAttributedString
        public let anchors: [String: Int]
        /// With `anchors`, the stretch of text a footnote's `id` covers.
        public let anchorEnds: [String: Int]
        /// Print-edition page starts; an index links these with text that looks like note numbers.
        public let pageBreaks: Set<String>

        init(text: NSAttributedString, anchors: [String: Int], anchorEnds: [String: Int] = [:],
             pageBreaks: Set<String> = []) {
            self.text = text
            self.anchors = anchors
            self.anchorEnds = anchorEnds
            self.pageBreaks = pageBreaks
        }
    }

    /// From `epub:type` or `role`.
    enum LinkRole: String {
        case noteReference
        case backlink
    }

    static let linkRoleKey = NSAttributedString.Key("dev.local.qlall.xhtml.linkRole")

    public static func build(_ data: Data, theme: Theme, context: Context? = nil) -> Rendered {
        let delegate = Delegate(theme: theme, context: context)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        let ok = parser.parse()

        // Empty but well-formed is an empty page: the fallbacks would print its `<title>` and CSS.
        func rendered(_ delegate: Delegate, _ text: NSAttributedString) -> Rendered {
            Rendered(text: text, anchors: delegate.anchors, anchorEnds: delegate.anchorEnds,
                     pageBreaks: delegate.pageBreaks)
        }
        if ok { return rendered(delegate, delegate.finish()) }

        let html = Delegate(theme: theme, context: context)
        if HTMLTreeWalker.walk(data, into: html) {
            let text = html.finish()
            if text.length > 0 { return rendered(html, text) }
        }

        let text = TextFallback.strip(data)
        return Rendered(
            text: NSAttributedString(
                string: text,
                attributes: [
                    .font: NSFont.systemFont(ofSize: Design.TypeSize.reading * (context?.textScale ?? 1)),
                    .foregroundColor: theme.foreground.nsColor
                ]
            ),
            anchors: [:]
        )
    }

    // MARK: Parsing

    final class Delegate: NSObject, XMLParserDelegate {
        /// Comics can have hundreds per file; the rest fall back to alt text.
        private static let maxImages = 80
        private static let maxImageTableCharacters = 600
        private static let maxImageTableColumns = 12
        private static let maxImageTableRows = 400
        /// Each is measured cell by cell; the rest read as running text.
        private static let maxImageTables = 100
        /// Otherwise `colspan` could pad every row out to thousands of empty cells.
        private static let maxRowCells = 64
        /// UTF-16 units; stops markup that expands, and oversized single-file (Mobipocket) books.
        private static let maxOutputLength = 32 * 1024 * 1024
        /// Each text run walks the open elements, so depth multiplies cost; `XMLParser` has no limit.
        private static let maxElementDepth = 128
        private static let maxListIndent = 16

        private static let blockTags: Set<String> = [
            "p", "div", "section", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "pre",
            "article", "aside", "header", "footer", "figure", "figcaption", "dl", "address",
        ]
        private static let headingTags: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]

        private let theme: Theme
        private let context: Context?
        private let scale: CGFloat
        private var output = NSMutableAttributedString()
        /// Non-empty exactly when the current `output` is a table cell.
        private var outputStack: [NSMutableAttributedString] = []
        private var stack: [String] = []
        private var idStack: [String?] = []
        private var ignoreDepth = 0
        private var overDepth = 0
        private var insideSVG = false
        private var listCounters: [Int] = []
        private var pendingText = ""
        private var linkStack: [(url: URL?, role: LinkRole?)] = []
        private var imageCount = 0
        private var imageTableCount = 0
        private var isFull = false
        private(set) var anchors: [String: Int] = [:]
        private(set) var anchorEnds: [String: Int] = [:]
        private(set) var pageBreaks: Set<String> = []

        private struct TableState {
            var rows: [[NSAttributedString]] = []
            var row: [NSAttributedString]?
            var anchorIDs: [String] = []
        }
        private var tables: [TableState] = []
        private var cellSpans: [Int] = []

        init(theme: Theme, context: Context? = nil) {
            self.theme = theme
            self.context = context
            self.scale = max(context?.textScale ?? 1, 0.1)
        }

        func finish() -> NSAttributedString {
            flushText()
            while endsWithNewlines(2) {
                output.deleteCharacters(in: NSRange(location: output.length - 1, length: 1))
            }
            if isFull {
                append("\n\nThe rest is too long to show here.", attributes: [
                    .font: NSFont.systemFont(ofSize: Design.TypeSize.reading * scale),
                    .foregroundColor: theme.secondary.nsColor
                ])
            }
            return output
        }

        // MARK: Element handling

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?,
            attributes: [String: String]
        ) {
            start(elementName, attributes: attributes)
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            characters(string)
        }

        /// `XMLParser` silently drops undeclared entities (`&nbsp;` under XHTML 1.1);
        /// abort so `build` falls back to the HTML parser.
        func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? {
            parser.abortParsing()
            return nil
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            guard let text = String(data: CDATABlock, encoding: .utf8) else { return }
            characters(text)
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?
        ) {
            end(elementName)
        }

        func start(_ elementName: String, attributes: [String: String]) {
            let tag = elementName.lowercased()
            if !isFull, outputStack.isEmpty, output.length >= Self.maxOutputLength { isFull = true }
            if ignoreDepth > 0 || isFull || ignored.contains(tag) {
                if isFull {
                    // Skipped whole, like an ignored element.
                } else if ignoreDepth == 0, tag == "svg" {
                    insideSVG = true
                } else if insideSVG, tag == "image" {
                    // `xlink:href` through XMLParser, bare `href` through libxml2.
                    flushText()
                    appendImage(source: attributes["xlink:href"] ?? attributes["href"], alt: nil)
                }
                ignoreDepth += 1
                return
            }
            guard stack.count < Self.maxElementDepth else {
                overDepth += 1
                return
            }
            flushText()
            stack.append(tag)
            let id = (attributes["id"] ?? attributes["name"]).flatMap { $0.isEmpty ? nil : $0 }
            idStack.append(id)
            if let id, Self.isPageBreak(attributes) { pageBreaks.insert(id) }

            switch tag {
            case _ where Self.blockTags.contains(tag):
                breakParagraph()
            case "dt", "dd":
                breakLine()
            case "br":
                append("\n", attributes: inlineAttributes())
            case "hr":
                breakParagraph()
                let rule = NSMutableParagraphStyle()
                rule.paragraphSpacingBefore = Design.Space.l * scale
                rule.paragraphSpacing = Design.Space.l * scale
                append(" \n", attributes: [
                    .font: NSFont.systemFont(ofSize: Design.TypeSize.ui * scale),
                    .paragraphStyle: rule,
                    .qlRule: true,
                ])
            case "ul":
                listCounters.append(0)
                breakParagraph()
            case "ol":
                listCounters.append(1)
                breakParagraph()
            case "li":
                breakLine()
                append(bullet(), attributes: [
                    .font: NSFont.systemFont(ofSize: Design.TypeSize.reading * scale),
                    .foregroundColor: NSColor.tertiaryLabelColor
                ])
            case "a":
                linkStack.append((resolveLink(attributes["href"]), Self.linkRole(attributes)))
            case "img":
                appendImage(source: attributes["src"], alt: attributes["alt"])
            case "table":
                breakParagraph()
                tables.append(TableState())
            case "tr":
                if !tables.isEmpty { tables[tables.count - 1].row = [] }
            case "td", "th":
                if tables.isEmpty {
                    cellSpans.append(0)
                } else {
                    outputStack.append(output)
                    output = NSMutableAttributedString()
                    cellSpans.append(min(max(Int(attributes["colspan"] ?? "") ?? 1, 1), 50))
                }
            default:
                break
            }

            // After the switch, so the offset skips the block break's newline.
            // `name` is the XHTML 1.1 spelling older books still use.
            if let id {
                if outputStack.isEmpty {
                    anchors[id] = output.length
                } else if !tables.isEmpty {
                    // A cell is drawn into the table's picture, so its offset means nothing.
                    tables[tables.count - 1].anchorIDs.append(id)
                }
            }
        }

        func characters(_ string: String) {
            guard ignoreDepth == 0, !isFull else { return }
            pendingText += string
        }

        func end(_ elementName: String) {
            let tag = elementName.lowercased()
            if ignoreDepth > 0 {
                ignoreDepth -= 1
                if ignoreDepth == 0 { insideSVG = false }
                return
            }
            if overDepth > 0 {
                overDepth -= 1
                return
            }
            flushText()
            if stack.last == tag {
                stack.removeLast()
                // Before the block break, so the end is the element's own last character.
                if let id = idStack.popLast() ?? nil, outputStack.isEmpty, let start = anchors[id] {
                    anchorEnds[id] = max(start, output.length)
                }
            }

            switch tag {
            case _ where Self.blockTags.contains(tag):
                breakParagraph()
            case "dt", "dd":
                breakLine()
            case "ul", "ol":
                if !listCounters.isEmpty { listCounters.removeLast() }
                breakParagraph()
            case "li":
                breakLine()
            case "a":
                if !linkStack.isEmpty { linkStack.removeLast() }
            case "td", "th":
                endCell()
            case "tr":
                if !tables.isEmpty, let row = tables[tables.count - 1].row {
                    tables[tables.count - 1].rows.append(row)
                    tables[tables.count - 1].row = nil
                }
            case "table":
                endTable()
            default:
                break
            }
        }

        // MARK: Text

        /// Collapses whitespace like HTML, except inside `pre`.
        private func flushText() {
            guard !pendingText.isEmpty else { return }
            let raw = pendingText
            pendingText = ""

            let preformatted = stack.contains("pre")
            let text = preformatted ? raw : collapse(raw)
            guard !text.isEmpty else { return }
            if text == " ", output.length == 0 || endsWithNewlines(1) { return }

            append(text, attributes: inlineAttributes())
        }

        private func collapse(_ text: String) -> String {
            var result = ""
            var lastWasSpace = false
            for character in text {
                if character.isWhitespace {
                    if !lastWasSpace { result.append(" ") }
                    lastWasSpace = true
                } else {
                    result.append(character)
                    lastWasSpace = false
                }
            }
            return result
        }

        private func inlineAttributes() -> [NSAttributedString.Key: Any] {
            var size = Design.TypeSize.reading * scale
            var weight: NSFont.Weight = .regular
            var italic = false
            var color = theme.foreground.nsColor
            var monospaced = false
            var underline = false
            var baseline: CGFloat = 0

            for tag in stack {
                switch tag {
                case "h1": size = Design.TypeSize.h1 * scale; weight = .semibold
                case "h2": size = Design.TypeSize.h2 * scale; weight = .semibold
                case "h3", "h4", "h5", "h6": size = Design.TypeSize.h3 * scale; weight = .semibold
                case "strong", "b", "th": weight = .semibold
                case "em", "i", "cite", "dfn": italic = true
                case "code", "kbd", "samp", "pre": monospaced = true
                case "blockquote": color = .secondaryLabelColor; italic = true
                case "a": color = .linkColor; underline = true
                case "small": size = Design.TypeSize.ui * scale
                case "sub": size = Design.TypeSize.ui * scale; baseline = -size * 0.15
                case "sup": size = Design.TypeSize.ui * scale; baseline = size * 0.35
                default: break
                }
            }

            var font: NSFont = monospaced
                ? Design.mono(size * Design.TypeSize.code / Design.TypeSize.reading)
                : .systemFont(ofSize: size, weight: weight)
            if italic {
                font = font.adding(.italic)
            }

            var attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: paragraphStyle(size: size)
            ]
            if underline {
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            if baseline != 0 {
                attributes[.baselineOffset] = baseline
            }
            if let link = linkStack.last {
                if let url = link.url { attributes[.link] = url }
                if let role = link.role { attributes[linkRoleKey] = role.rawValue }
            }
            return attributes
        }

        /// Books carry `epub:type`, the ARIA `role`, or both.
        private static func linkRole(_ attributes: [String: String]) -> LinkRole? {
            let words = roleWords(attributes)
            if words.contains("noteref") || words.contains("doc-noteref") { return .noteReference }
            if words.contains("backlink") || words.contains("doc-backlink") { return .backlink }
            return nil
        }

        private static func isPageBreak(_ attributes: [String: String]) -> Bool {
            let words = roleWords(attributes)
            return words.contains("pagebreak") || words.contains("doc-pagebreak")
        }

        private static func roleWords(_ attributes: [String: String]) -> [Substring] {
            "\(attributes["epub:type"] ?? "") \(attributes["role"] ?? "")".lowercased().split(separator: " ")
        }

        private func paragraphStyle(size: CGFloat) -> NSMutableParagraphStyle {
            let style = NSMutableParagraphStyle()
            if stack.contains(where: Self.headingTags.contains) {
                style.lineHeightMultiple = Design.compactLeading
                style.paragraphSpacingBefore = Design.Space.l * scale
                style.paragraphSpacing = Design.Space.xs * scale
            } else {
                style.lineHeightMultiple = Design.readingLeading
                style.paragraphSpacing = Design.Space.m * scale
            }
            let depth = min(stack.filter { $0 == "ul" || $0 == "ol" }.count, Self.maxListIndent)
            if depth > 0 {
                style.firstLineHeadIndent = CGFloat(depth - 1) * Design.indent
                style.headIndent = CGFloat(depth) * Design.indent
            }
            if stack.contains("blockquote") {
                style.firstLineHeadIndent += Design.indent
                style.headIndent += Design.indent
            }
            if depth > 0 {
                // The marker ends in a tab so the text aligns with its wrapped lines.
                style.tabStops = [NSTextTab(textAlignment: .left, location: style.headIndent)]
            }
            return style
        }

        private func bullet() -> String {
            guard let counter = listCounters.last, counter != 0 else { return "•\t" }
            listCounters[listCounters.count - 1] = counter + 1
            return "\(counter).\t"
        }

        // MARK: Links

        /// `nil` for web links and anything else a preview should not follow.
        private func resolveLink(_ href: String?) -> URL? {
            guard let context, let href, !href.isEmpty else { return nil }
            let parts = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            let file = String(parts[0])
            let fragment = parts.count > 1
                ? (String(parts[1]).removingPercentEncoding ?? String(parts[1]))
                : nil
            if let scheme = URL(string: file)?.scheme, !scheme.isEmpty { return nil }
            let path = file.isEmpty
                ? context.chapterPath
                : EPUBDocument.archivePath(file, relativeTo: (context.chapterPath as NSString).deletingLastPathComponent)
            return EPUBLink.url(path: path, fragment: fragment)
        }

        // MARK: Images

        private func appendImage(source: String?, alt: String?) {
            if let attachment = loadImage(source) {
                let run = NSMutableAttributedString(attachment: attachment)
                let whole = NSRange(location: 0, length: run.length)
                if attachment.bounds.height <= 28 {
                    run.addAttributes(inlineAttributes(), range: whole)
                    output.append(run)
                } else {
                    breakLine()
                    var attributes = inlineAttributes()
                    let style = paragraphStyle(size: Design.TypeSize.reading * scale)
                    style.alignment = .center
                    style.lineHeightMultiple = 1
                    style.paragraphSpacing = Design.Space.l * scale
                    attributes[.paragraphStyle] = style
                    attributes.removeValue(forKey: .link)
                    run.addAttributes(attributes, range: whole)
                    output.append(run)
                    output.append(NSAttributedString(string: "\n", attributes: attributes))
                }
                return
            }

            let label = alt.flatMap { $0.isEmpty ? nil : $0 } ?? "image"
            breakLine()
            append("[\(label)]\n", attributes: [
                .font: Design.mono(Design.TypeSize.ui * scale),
                .foregroundColor: NSColor.secondaryLabelColor
            ])
        }

        private func loadImage(_ source: String?) -> NSTextAttachment? {
            guard let context, let source, !source.isEmpty, imageCount < Self.maxImages else { return nil }
            var file = source
            if let cut = file.firstIndex(where: { $0 == "#" || $0 == "?" }) { file = String(file[..<cut]) }
            if let scheme = URL(string: file)?.scheme, !scheme.isEmpty { return nil }
            let path = EPUBDocument.archivePath(file, relativeTo: (context.chapterPath as NSString).deletingLastPathComponent)
            guard let data = context.images[path] else { return nil }
            imageCount += 1
            return EPUBImages.attachment(for: data, isVector: path.lowercased().hasSuffix(".svg"))
        }

        // MARK: Tables

        private func endCell() {
            let span = cellSpans.popLast() ?? 0
            // A cell outside any table (span 0) never swapped the buffer.
            guard span > 0, let outer = outputStack.popLast() else { return }
            while endsWithNewlines(1) {
                output.deleteCharacters(in: NSRange(location: output.length - 1, length: 1))
            }
            let cell = output
            output = outer
            guard !tables.isEmpty else { return }
            var row = tables[tables.count - 1].row ?? []
            if row.count < Self.maxRowCells {
                row.append(cell)
                let padding = min(span - 1, Self.maxRowCells - row.count)
                row += [NSAttributedString](repeating: NSAttributedString(), count: padding)
            } else if cell.length > 0 {
                let last = row[row.count - 1] as? NSMutableAttributedString
                    ?? NSMutableAttributedString(attributedString: row[row.count - 1])
                if last.length > 0 { last.append(NSAttributedString(string: " ")) }
                last.append(cell)
                row[row.count - 1] = last
            }
            tables[tables.count - 1].row = row
        }

        private func endTable() {
            guard let state = tables.popLast() else { return }
            var rows = state.rows.filter { !$0.isEmpty }
            if let open = state.row, !open.isEmpty { rows.append(open) }
            breakParagraph()
            let start = output.length
            for id in state.anchorIDs where anchors[id] == nil { anchors[id] = start }
            guard !rows.isEmpty else { return }

            let columns = rows.map(\.count).max() ?? 0
            let longest = rows.joined().map(\.length).max() ?? 0
            let asPicture = columns > 1 && columns <= Self.maxImageTableColumns
                && rows.count <= Self.maxImageTableRows && longest <= Self.maxImageTableCharacters
                && imageTableCount < Self.maxImageTables

            if asPicture, let attachment = tableAttachment(rows: rows, columns: columns) {
                imageTableCount += 1
                let style = paragraphStyle(size: Design.TypeSize.reading * scale)
                style.lineHeightMultiple = 1
                style.paragraphSpacingBefore = Design.Space.xs * scale
                style.paragraphSpacing = Design.Space.l * scale
                let run = NSMutableAttributedString(attachment: attachment)
                run.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: run.length))
                output.append(run)
                output.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: style]))
                return
            }

            if columns > 1 && longest <= Self.maxImageTableCharacters {
                // Too wide for a picture: one line per row; empty cells are skipped
                // or a `colspan`-padded row would be all separators.
                for row in rows {
                    let line = NSMutableAttributedString()
                    for cell in row where cell.length > 0 {
                        if line.length > 0 {
                            line.append(NSAttributedString(string: "  │  ", attributes: [
                                .font: NSFont.systemFont(ofSize: Design.TypeSize.reading * scale),
                                .foregroundColor: NSColor.tertiaryLabelColor
                            ]))
                        }
                        line.append(cell)
                    }
                    guard line.length > 0 else { continue }
                    breakLine()
                    output.append(line)
                    breakLine()
                }
                return
            }

            // A layout table or one holding prose: cells are just paragraphs.
            for cell in rows.joined() where cell.length > 0 {
                breakLine()
                output.append(cell)
                breakLine()
            }
        }

        private func tableAttachment(rows: [[NSAttributedString]], columns: Int) -> NSTextAttachment? {
            let compact = NSMutableParagraphStyle()
            compact.lineHeightMultiple = Design.compactLeading
            let padded = rows.map { row -> [NSAttributedString] in
                var cells = row.map { cell -> NSAttributedString in
                    let text = NSMutableAttributedString(attributedString: cell)
                    let whole = NSRange(location: 0, length: text.length)
                    text.addAttribute(.paragraphStyle, value: compact, range: whole)
                    text.removeAttribute(.link, range: whole)
                    return text
                }
                cells += Array(repeating: NSAttributedString(), count: columns - cells.count)
                return cells
            }

            let font = NSFont.systemFont(ofSize: Design.TypeSize.code * scale)
            let alignments = [Markdown.Table.ColumnAlignment?](repeating: nil, count: columns)
            guard let image = MarkdownTableImage.render(
                rows: padded, alignments: alignments,
                availableWidth: EPUBImages.maxWidth, lineHeight: Design.lineHeight(of: font)
            ) else { return nil }

            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = CGRect(origin: .zero, size: image.size)
            return attachment
        }

        // MARK: Output plumbing

        private func append(_ string: String, attributes: [NSAttributedString.Key: Any]) {
            output.append(NSAttributedString(string: string, attributes: attributes))
        }

        /// Reads UTF-16 units: bridging `output.string` per element is quadratic.
        private func endsWithNewlines(_ count: Int) -> Bool {
            let length = output.length
            guard length >= count else { return false }
            let text = output.mutableString
            return (length - count..<length).allSatisfy { text.character(at: $0) == 0x0A }
        }

        private func breakLine() {
            guard output.length > 0, !endsWithNewlines(1) else { return }
            append("\n", attributes: inlineAttributes())
        }

        private func breakParagraph() {
            guard output.length > 0 else { return }
            // A blank line inside a table cell would only make the row taller.
            if !outputStack.isEmpty { breakLine(); return }
            if endsWithNewlines(2) { return }
            breakLine()
            append("\n", attributes: inlineAttributes())
        }
    }
}


/// Replays a libxml2 HTML parse into the XHTML delegate, so styling is identical.
/// libxml2 recovers like a browser (unclosed `<p>`, entities, `mbp:` prefixes).
private enum HTMLTreeWalker {
    static func walk(_ data: Data, into delegate: XHTMLAttributedBuilder.Delegate) -> Bool {
        guard !data.isEmpty, data.count < Int(Int32.max) else { return false }
        let options = Int32(HTML_PARSE_RECOVER.rawValue | HTML_PARSE_NONET.rawValue
            | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue)
        // Mobipocket is normalised to UTF-8 and EPUB is UTF-8 by rule; sniff only otherwise.
        let encoding: String? = String(data: data, encoding: .utf8) != nil ? "utf-8" : nil
        let document = data.withUnsafeBytes { raw -> htmlDocPtr? in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: CChar.self) else { return nil }
            return htmlReadMemory(base, Int32(raw.count), nil, encoding, options)
        }
        guard let document else { return false }
        defer { xmlFreeDoc(document) }
        guard let root = xmlDocGetRootElement(document) else { return false }
        visit(root, into: delegate)
        return true
    }

    private static func visit(_ first: xmlNodePtr, into delegate: XHTMLAttributedBuilder.Delegate) {
        var node: xmlNodePtr? = first
        while let current = node {
            switch current.pointee.type {
            case XML_ELEMENT_NODE:
                let name = current.pointee.name.map { String(cString: $0) } ?? ""
                delegate.start(name, attributes: attributes(of: current))
                // libxml2 already caps nesting at 256.
                if let children = current.pointee.children { visit(children, into: delegate) }
                delegate.end(name)
            case XML_TEXT_NODE, XML_CDATA_SECTION_NODE:
                if let content = current.pointee.content {
                    delegate.characters(String(cString: content))
                }
            default:
                break
            }
            node = current.pointee.next
        }
    }

    private static func attributes(of node: xmlNodePtr) -> [String: String] {
        var result: [String: String] = [:]
        var attribute = node.pointee.properties
        while let current = attribute {
            if let name = current.pointee.name,
               let content = current.pointee.children?.pointee.content {
                result[String(cString: name)] = String(cString: content)
            }
            attribute = current.pointee.next
        }
        return result
    }
}

enum TextFallback {
    static func strip(_ data: Data) -> String {
        let source = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        var result = ""
        var insideTag = false
        for character in source {
            switch character {
            case "<": insideTag = true
            case ">": insideTag = false; result.append(" ")
            default: if !insideTag { result.append(character) }
            }
        }
        return [("nbsp", " "), ("amp", "&"), ("lt", "<"), ("gt", ">"), ("quot", "\"")]
            .reduce(result) { $0.replacingOccurrences(of: "&\($1.0);", with: $1.1) }
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

extension NSFont {
    /// Via the descriptor: `NSFontManager.convert` is a shared object with no thread-safety promise.
    func adding(_ traits: NSFontDescriptor.SymbolicTraits) -> NSFont {
        let descriptor = fontDescriptor
        return NSFont(descriptor: descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(traits)),
                      size: pointSize) ?? self
    }
}
