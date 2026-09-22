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
    /// The parsed tree. Not `Sendable` itself, so it stays behind `body`.
    public let source: String

    /// YAML front matter, verbatim and unparsed, if the file opened with a
    /// `---` fence. Jekyll, Hugo, Obsidian and Quarto all use it, and showing
    /// it as an opaque block beats letting the parser render it as a heading
    /// followed by garbage.
    public let frontMatter: String?

    /// Title used for the header line: the first level-1 heading, falling back
    /// to a `title:` line in the front matter, falling back to the file name.
    public let title: String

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

        title = Self.firstHeading(in: body)
            ?? Self.frontMatterTitle(matter)
            ?? url.deletingPathExtension().lastPathComponent
    }

    /// Builds the syntax tree. Kept as a method rather than a stored property
    /// because `Document` is not `Sendable` and this type crosses actors.
    public func parsed() -> Document {
        Document(parsing: source, options: [.parseBlockDirectives])
    }

    // MARK: Front matter

    /// Splits a leading `---` fenced block off the top of the file.
    ///
    /// Only a fence on the very first line counts; a `---` further down is a
    /// thematic break and belongs to the document.
    static func splitFrontMatter(_ text: String) -> (matter: String?, body: String) {
        var lines = text.components(separatedBy: "\n")
        guard let first = lines.first, first.trimmingCharacters(in: .whitespaces) == "---" else {
            return (nil, text)
        }
        lines.removeFirst()
        var matter: [String] = []
        while !lines.isEmpty {
            let line = lines.removeFirst()
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "---" || trimmed == "..." {
                return (matter.joined(separator: "\n"), lines.joined(separator: "\n"))
            }
            matter.append(line)
        }
        // Unterminated fence: it was a thematic break after all.
        return (nil, text)
    }

    static func frontMatterTitle(_ matter: String?) -> String? {
        guard let matter else { return nil }
        for line in matter.components(separatedBy: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == "title" else { continue }
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            let unquoted = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            return unquoted.isEmpty ? nil : unquoted
        }
        return nil
    }

    /// First ATX or setext level-1 heading, scanned textually so we do not have
    /// to build the whole tree just to fill in a header label.
    static func firstHeading(in body: String) -> String? {
        var inFence = false
        var previous: String?
        for raw in body.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                inFence.toggle()
                previous = nil
                continue
            }
            if inFence { continue }
            if line.hasPrefix("# ") {
                let title = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty { return title }
            }
            // Setext: a run of `=` directly under a non-empty line.
            if let previous, !previous.isEmpty, !line.isEmpty,
               line.allSatisfy({ $0 == "=" }) {
                return previous
            }
            previous = line
        }
        return nil
    }

    /// `Markdown · 2,400 words · 10 min read`. Word count is on the source,
    /// so it includes link targets and code — close enough for a glance,
    /// and it costs one pass over text we already hold.
    public var summary: String {
        let words = source.split(whereSeparator: \.isWhitespace).count
        var parts = ["Markdown", Human.count(words, "word")]
        let minutes = Int((Double(words) / 230).rounded(.up))
        if words >= 230 { parts.append("\(minutes) min read") }
        if encoding != .utf8 { parts.append(encodingName) }
        return Human.fields(parts)
    }

    private var encodingName: String {
        switch encoding {
        case .utf16, .utf16LittleEndian, .utf16BigEndian: return "UTF-16"
        case .windowsCP1252: return "Windows-1252"
        case .isoLatin1: return "Latin-1"
        default: return "CP437"
        }
    }
}
