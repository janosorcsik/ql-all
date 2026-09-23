import AppKit
import Foundation
internal import libxml2

/// Turns an EPUB chapter's XHTML into an `NSAttributedString`.
///
/// This is deliberately a small, hand-written subset rather than
/// `NSAttributedString(html:)`. The AppKit HTML importer spins up a WebKit
/// parser, must run on the main thread, is slow enough to be visible on a
/// chapter of any length, and — the part that actually rules it out — it will
/// happily fetch remote resources referenced by the document. A Quick Look
/// extension has no business making network requests.
///
/// EPUB content documents are required to be well-formed XHTML, so `XMLParser`
/// is tried first: strict, streaming, no network, no main-thread rule.
/// Markup it rejects — Mobipocket's HTML always, and EPUBs that use `&nbsp;`
/// or leave a tag open — goes through libxml2's forgiving HTML parser, with
/// networking disabled. Plain text is the last resort (see `build`).
@MainActor
public enum XHTMLAttributedBuilder {
    /// Elements whose entire subtree is thrown away.
    nonisolated private static let ignored: Set<String> = [
        "script", "style", "head", "title", "meta", "link", "svg"
    ]

    /// A rendered chapter plus the character offset of every `id` in it.
    ///
    /// The anchors are what makes a table of contents actually navigate: EPUB
    /// entries routinely point at `chapter3.xhtml#section-2`, and without a map
    /// from fragment to character index the only honest thing a reader can do
    /// is dump the reader at the top of the file every time.
    public struct Rendered {
        public let text: NSAttributedString
        public let anchors: [String: Int]
    }

    public static func build(_ data: Data, theme: Theme) -> Rendered {
        let delegate = Delegate(theme: theme)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        let ok = parser.parse()

        let result = delegate.finish()
        if ok, result.length > 0 {
            return Rendered(text: result, anchors: delegate.anchors)
        }

        let html = Delegate(theme: theme)
        if HTMLTreeWalker.walk(data, into: html) {
            let text = html.finish()
            if text.length > 0 { return Rendered(text: text, anchors: html.anchors) }
        }

        // Nothing parsed at all: strip the tags and show the words. A reader
        // would rather see unstyled prose than an error.
        let text = TextFallback.strip(data)
        return Rendered(
            text: NSAttributedString(
                string: text,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 16),
                    .foregroundColor: theme.foreground.nsColor
                ]
            ),
            anchors: [:]
        )
    }

    // MARK: Parsing

    final class Delegate: NSObject, XMLParserDelegate {
        private let theme: Theme
        private let output = NSMutableAttributedString()
        private var stack: [String] = []
        private var ignoreDepth = 0
        /// Ordered-list counters, one per nesting level.
        private var listCounters: [Int] = []
        private var pendingText = ""
        /// Fragment identifier -> character offset in `output`.
        private(set) var anchors: [String: Int] = [:]

        init(theme: Theme) {
            self.theme = theme
        }

        func finish() -> NSAttributedString {
            flushText()
            // Collapse the run of blank lines that block elements leave behind.
            while endsWithNewlines(2) {
                output.deleteCharacters(in: NSRange(location: output.length - 1, length: 1))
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
            if ignoreDepth > 0 || ignored.contains(tag) {
                ignoreDepth += 1
                return
            }
            flushText()
            stack.append(tag)

            switch tag {
            case "p", "div", "section", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "pre":
                breakParagraph()
            case "br":
                append("\n", attributes: inlineAttributes())
            case "hr":
                breakParagraph()
                append("\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\n", attributes: [
                    .font: monoFont(theme, 13),
                    .foregroundColor: theme.secondary.nsColor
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
                    .font: monoFont(theme, 16),
                    .foregroundColor: theme.secondary.nsColor
                ])
            case "img":
                // No image loading: the bytes live inside the zip and a Quick
                // Look preview does not need to unpack them to be useful.
                let label = attributes["alt"].flatMap { $0.isEmpty ? nil : $0 } ?? "image"
                breakLine()
                append("[\(label)]\n", attributes: [
                    .font: monoFont(theme, 12),
                    .foregroundColor: theme.secondary.nsColor
                ])
            default:
                break
            }

            // Recorded after the switch so the offset lands on the element's own
            // text rather than on the newline the block break just emitted.
            // `name` is the XHTML 1.1 spelling that older books still use.
            if let id = attributes["id"] ?? attributes["name"], !id.isEmpty {
                anchors[id] = output.length
            }
        }

        func characters(_ string: String) {
            guard ignoreDepth == 0 else { return }
            pendingText += string
        }

        func end(_ elementName: String) {
            let tag = elementName.lowercased()
            if ignoreDepth > 0 {
                ignoreDepth -= 1
                return
            }
            flushText()
            if stack.last == tag { stack.removeLast() }

            switch tag {
            case "p", "div", "section", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "pre":
                breakParagraph()
            case "ul", "ol":
                if !listCounters.isEmpty { listCounters.removeLast() }
                breakParagraph()
            case "li":
                breakLine()
            default:
                break
            }
        }

        // MARK: Text

        /// Emit whatever characters have accumulated, with the style implied by
        /// the tag stack. Whitespace is collapsed the way HTML collapses it,
        /// except inside `pre`.
        private func flushText() {
            guard !pendingText.isEmpty else { return }
            let raw = pendingText
            pendingText = ""

            let preformatted = stack.contains("pre")
            let text = preformatted ? raw : collapse(raw)
            guard !text.isEmpty else { return }
            // A collapsed run that is nothing but a space is only meaningful
            // between two words, never at the start of a block.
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
            // 16 pt base: book prose at 14 pt reads like UI chrome, not a page.
            var size: CGFloat = 16
            var weight: NSFont.Weight = .regular
            var italic = false
            var color = theme.foreground.nsColor
            var monospaced = false
            var underline = false

            for tag in stack {
                switch tag {
                case "h1": size = 28; weight = .bold
                case "h2": size = 23; weight = .bold
                case "h3": size = 19; weight = .semibold
                case "h4", "h5", "h6": size = 17; weight = .semibold
                case "strong", "b": weight = .semibold
                case "em", "i", "cite", "dfn": italic = true
                case "code", "kbd", "samp", "pre": monospaced = true
                case "blockquote": color = theme.secondary.nsColor; italic = true
                case "a": color = theme.accent.nsColor; underline = true
                case "small", "sub", "sup": size = 12
                default: break
                }
            }

            var font: NSFont = monospaced
                ? monoFont(theme, size - 1)
                : .systemFont(ofSize: size, weight: weight)
            if italic {
                let manager = NSFontManager.shared
                font = manager.convert(font, toHaveTrait: .italicFontMask)
            }

            var attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: paragraphStyle(size: size)
            ]
            if underline {
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            return attributes
        }

        private func paragraphStyle(size: CGFloat) -> NSParagraphStyle {
            let style = NSMutableParagraphStyle()
            style.lineHeightMultiple = 1.4
            style.paragraphSpacing = size * 0.5
            // Indent list items so nesting reads at a glance.
            let depth = stack.filter { $0 == "ul" || $0 == "ol" }.count
            if depth > 0 {
                style.firstLineHeadIndent = CGFloat(depth) * 18
                style.headIndent = CGFloat(depth) * 18 + 14
            }
            if stack.contains("blockquote") {
                style.firstLineHeadIndent += 20
                style.headIndent += 20
            }
            return style
        }

        private func bullet() -> String {
            guard let counter = listCounters.last else { return "• " }
            if counter == 0 { return "• " }
            listCounters[listCounters.count - 1] = counter + 1
            return "\(counter). "
        }

        // MARK: Output plumbing

        private func append(_ string: String, attributes: [NSAttributedString.Key: Any]) {
            output.append(NSAttributedString(string: string, attributes: attributes))
        }

        /// Whether the output ends in `count` newlines. Reads UTF-16 units off
        /// the end: `output.string` bridges the whole buffer to a Swift
        /// String, and doing that per element made a long chapter quadratic.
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
            if endsWithNewlines(2) { return }
            breakLine()
            append("\n", attributes: inlineAttributes())
        }
    }
}

/// Replays an HTML document parsed by libxml2 into the same delegate the
/// XHTML path uses, so both produce identical styling.
///
/// libxml2's HTML parser recovers the way browsers do: unclosed `<p>`, bare
/// `<br>`, HTML named entities and unbound prefixes like `mbp:` are all
/// accepted. `HTML_PARSE_NONET` keeps it off the network.
private enum HTMLTreeWalker {
    static func walk(_ data: Data, into delegate: XHTMLAttributedBuilder.Delegate) -> Bool {
        guard !data.isEmpty, data.count < Int(Int32.max) else { return false }
        let options = Int32(HTML_PARSE_RECOVER.rawValue | HTML_PARSE_NONET.rawValue
            | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue)
        // Mobipocket text is normalised to UTF-8 before it gets here, and
        // EPUB is UTF-8 by rule; only fall back to sniffing when it is not.
        let encoding: String? = String(data: data, encoding: .utf8) != nil ? "utf-8" : nil
        let document = data.withUnsafeBytes { raw -> htmlDocPtr? in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: CChar.self) else { return nil }
            return htmlReadMemory(base, Int32(raw.count), nil, encoding, options)
        }
        guard let document else { return false }
        defer { xmlFreeDoc(document) }
        guard let root = xmlDocGetRootElement(document) else { return false }
        visit(root, into: delegate, depth: 0)
        return true
    }

    private static func visit(_ first: xmlNodePtr, into delegate: XHTMLAttributedBuilder.Delegate, depth: Int) {
        var node: xmlNodePtr? = first
        while let current = node {
            switch current.pointee.type {
            case XML_ELEMENT_NODE:
                let name = current.pointee.name.map { String(cString: $0) } ?? ""
                delegate.start(name, attributes: attributes(of: current))
                // libxml2 already caps nesting at 256; this is belt and braces.
                if depth < 512, let children = current.pointee.children {
                    visit(children, into: delegate, depth: depth + 1)
                }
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

/// Last resort for books whose XHTML does not parse.
enum TextFallback {
    static func strip(_ data: Data) -> String {
        let source = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
        var result = ""
        var insideTag = false
        for character in source {
            switch character {
            case "<": insideTag = true
            case ">": insideTag = false; result.append(" ")
            default: if !insideTag { result.append(character) }
            }
        }
        return result
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

/// Monospaced face for `code`/`pre` runs.
///
/// A free function rather than `Theme.nsFont(size:)` because the XML parser
/// delegate below is not main-actor isolated, and font lookup does not need
/// to be: `NSFont(name:size:)` is a plain table lookup.
private func monoFont(_ theme: Theme, _ size: CGFloat) -> NSFont {
    NSFont(name: theme.monospaceName, size: size)
        ?? .monospacedSystemFont(ofSize: size, weight: .regular)
}
