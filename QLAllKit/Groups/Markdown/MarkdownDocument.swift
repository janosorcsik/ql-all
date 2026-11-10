import Foundation
import Markdown
internal import cmark_gfm
internal import cmark_gfm_extensions

/// A parsed Markdown file, ready to be turned into an attributed string.
///
/// Parsing is Apple's swift-markdown (cmark-gfm underneath), so tables,
/// strikethrough, task lists and autolinks all come for free and match what
/// GitHub renders. The Foundation built-in `AttributedString(markdown:)` was
/// the obvious alternative and was rejected: it has no tables, no GFM, and it
/// throws away the info string on a fenced code block, which is exactly the
/// piece we need to label a code block with its language.
public struct MarkdownDocument: Sendable {
    /// The Markdown source, minus any front matter. The tree is built from it
    /// on demand by `parsed()`.
    public let source: String

    /// YAML front matter, verbatim and unparsed, if the file opened with a
    /// `---` fence. Jekyll, Hugo, Obsidian and Quarto all use it, and showing
    /// it as an opaque block beats letting the parser render it as a heading
    /// followed by garbage.
    public let frontMatter: String?

    public let encoding: String.Encoding

    /// True when the document nests deeper than `maxNestingDepth`. It is
    /// then shown as its source instead of being rendered.
    public let isTooDeep: Bool

    /// 8 MB. Markdown files past that are generated logs, not prose.
    public static let sizeLimit = 8 * 1024 * 1024

    /// Deepest syntax tree handed to swift-markdown and to the attributed
    /// builder, counting every level from the document down to a text node.
    ///
    /// Both walk the tree recursively. cmark only limits lists opened on one
    /// line, so 6 KB of `>` makes a tree 6,000 deep, and on a background
    /// thread's 512 KB stack swift-markdown's converter overflows between
    /// 300 and 400 levels in a debug build (measured; at 64 it needs about
    /// 100 KB). That leaves a margin of five, and 64 is far past anything
    /// written by hand: ten nested lists with a quote and emphasis inside
    /// come to about 25. The builder also watches the stack itself.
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

    /// Builds the syntax tree. Kept as a method rather than a stored property
    /// because `Document` is not `Sendable` and this type crosses actors.
    ///
    /// No `.parseBlockDirectives`: that is DocC syntax, GitHub does not
    /// render it, and it would turn an ordinary line starting with `@name`
    /// into a directive whose text the builder never shows.
    ///
    /// A document that nests too deeply never reaches the parser: it comes
    /// back as one code block holding the source.
    public func parsed() -> Document {
        guard !isTooDeep else { return Document([CodeBlock(source)]) }
        return Document(parsing: source)
    }

    /// How deep the syntax tree of `source` goes, giving up once it is past
    /// `limit`.
    ///
    /// Measured on cmark's own tree, parsed with the options swift-markdown
    /// uses, so it is the depth swift-markdown would have to recurse to and
    /// not a guess from counting `>`. cmark builds, walks and frees its tree
    /// without recursion, so this is safe at any depth.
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

    // MARK: Front matter

    /// Splits a leading `---` fenced block off the top of the file.
    ///
    /// Only a fence on the very first line counts; a `---` further down is a
    /// thematic break and belongs to the document.
    static func splitFrontMatter(_ text: String) -> (matter: String?, body: String) {
        // Indexed, not `removeFirst()` in a loop: a `---` thematic break on
        // line one with no closing fence made that quadratic in the line
        // count. Shared line splitting also handles CRLF, which left every
        // fence as `---\r` and never matched.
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

    /// `Markdown · 2,400 words · 10 min read`. Word count is on the source,
    /// so it includes link targets and code — close enough for a glance,
    /// and it costs one pass over text we already hold.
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
