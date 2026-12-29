import Foundation
import Markdown
internal import cmark_gfm
internal import cmark_gfm_extensions

/// Parsed with swift-markdown (cmark-gfm), not `AttributedString(markdown:)`,
/// which has no GFM tables and drops a code fence's info string.
public struct MarkdownDocument: Sendable {
    /// The Markdown source, minus any front matter.
    public let source: String

    /// YAML front matter, verbatim, shown as an opaque block so the parser
    /// doesn't render it as a heading followed by garbage.
    public let frontMatter: String?

    public let encoding: String.Encoding

    /// Nests deeper than `maxNestingDepth`; shown as source instead.
    public let isTooDeep: Bool

    /// Markdown files past 8 MB are generated logs, not prose.
    public static let sizeLimit = 8 * 1024 * 1024

    /// swift-markdown and the builder recurse, and on a 512 KB background
    /// stack swift-markdown overflows at 300–400 levels (debug, measured).
    /// cmark doesn't limit `>` nesting, so 6 KB of `>` is 6,000 deep.
    /// Hand-written docs rarely exceed ~25.
    public static let maxNestingDepth = 64

    public init(url: URL) throws {
        let data = try TextFileReader.data(at: url, limit: Self.sizeLimit)
        let (text, encoding) = try TextFileReader.decode(data, legacy: .windowsCP1252)
        self.encoding = encoding

        let (matter, body) = Self.splitFrontMatter(text)
        frontMatter = matter
        source = body
        isTooDeep = Self.nestingDepth(of: body, stoppingPast: Self.maxNestingDepth) > Self.maxNestingDepth
    }

    /// A method, not a stored property: `Document` is not `Sendable`.
    /// No `.parseBlockDirectives`: DocC syntax would swallow lines starting with `@name`.
    public func parsed() -> Document {
        guard !isTooDeep else { return Document([CodeBlock(source)]) }
        return Document(parsing: source)
    }

    /// Measured on cmark's tree with swift-markdown's options; cmark is
    /// non-recursive, so this is safe at any depth.
    static func nestingDepth(of source: String, stoppingPast limit: Int) -> Int {
        cmark_gfm_core_extensions_ensure_registered()
        guard let parser = cmark_parser_new(CMARK_OPT_TABLE_SPANS | CMARK_OPT_SMART | CMARK_OPT_SOURCEPOS) else {
            return 0
        }
        defer { cmark_parser_free(parser) }
        for name in ["table", "strikethrough", "tasklist"] {
            cmark_parser_attach_syntax_extension(parser, cmark_find_syntax_extension(name))
        }
        var source = source
        source.withUTF8 { bytes in
            bytes.withMemoryRebound(to: CChar.self) { cmark_parser_feed(parser, $0.baseAddress, $0.count) }
        }
        guard let root = cmark_parser_finish(parser) else { return 0 }
        defer { cmark_node_free(root) }

        var node = root
        var depth = 1
        var deepest = 1
        while deepest <= limit {
            if let child = cmark_node_first_child(node) {
                node = child
                depth += 1
                deepest = max(deepest, depth)
                continue
            }
            while node != root, cmark_node_next(node) == nil, let parent = cmark_node_parent(node) {
                node = parent
                depth -= 1
            }
            guard node != root, let next = cmark_node_next(node) else { break }
            node = next
        }
        return deepest
    }

    /// Only a `---` on the very first line opens front matter.
    static func splitFrontMatter(_ text: String) -> (matter: String?, body: String) {
        let lines = TextFileReader.lines(text)
        guard let first = lines.first, first.trimmingCharacters(in: .whitespaces) == "---" else {
            return (nil, text)
        }
        for index in lines.indices.dropFirst() {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if trimmed == "---" || trimmed == "..." {
                let matter = lines[1..<index].joined(separator: "\n")
                let body = lines[(index + 1)...].joined(separator: "\n")
                return (matter, body)
            }
        }
        // Unterminated fence: it was a thematic break after all.
        return (nil, text)
    }

    /// `Markdown · 2,400 words · 10 min read`. Counts source words, link targets included.
    public var summary: String {
        let words = source.split(whereSeparator: \.isWhitespace).count
        var parts = ["Markdown", Human.count(words, "word")]
        let minutes = Int((Double(words) / 230).rounded(.up))
        if words >= 230 { parts.append("\(minutes) min read") }
        if encoding != .utf8 { parts.append(Human.encodingName(encoding)) }
        if isTooDeep { parts.append("nested too deeply to render, shown as source") }
        return Human.fields(parts)
    }
}
