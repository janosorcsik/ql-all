import Foundation
import Markdown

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

    /// 8 MB. Markdown files past that are generated logs, not prose.
    public static let sizeLimit = 8 * 1024 * 1024

    public init(url: URL) throws {
        let data = try TextFileReader.data(at: url, limit: Self.sizeLimit)
        let (text, encoding) = try TextFileReader.decode(data, legacy: .windowsCP1252)
        self.encoding = encoding

        let (matter, body) = Self.splitFrontMatter(text)
        frontMatter = matter
        source = body
    }

    /// Builds the syntax tree. Kept as a method rather than a stored property
    /// because `Document` is not `Sendable` and this type crosses actors.
    ///
    /// No `.parseBlockDirectives`: that is DocC syntax, GitHub does not
    /// render it, and it would turn an ordinary line starting with `@name`
    /// into a directive whose text the builder never shows.
    public func parsed() -> Document {
        Document(parsing: source)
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
        return Human.fields(parts)
    }
}
