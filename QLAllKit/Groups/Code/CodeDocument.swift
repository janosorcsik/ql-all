// Catch-all group: the extension claims public.data, so binaries arrive here
// too. Throwing makes Quick Look fall back to the next generator.

import Foundation

public struct CodeDocument: Sendable {

    public enum Mode: Sendable {
        case language(LanguageSpec)
        case log
        /// Readable text we recognise no grammar for.
        case plain
    }

    public let text: String
    public let mode: Mode
    public let encoding: String.Encoding
    public let lineCount: Int
    /// True when only a window of the file was read.
    public let isTruncated: Bool
    public let wrapsLongLines: Bool
    /// Language name for the header, or the file's extension in caps.
    public let languageName: String

    /// Ceiling for a whole-file read; anything over `windowBytes` is read
    /// through the window, so nothing is refused for size alone.
    public static let sizeLimit = 64 * 1024 * 1024
    public static let windowBytes = 512 * 1024
    /// `bplist00`
    private static let binaryPlistMagic: [UInt8] = [0x62, 0x70, 0x6C, 0x69, 0x73, 0x74, 0x30, 0x30]
    private static let binaryPlistLimit = 4 * 1024 * 1024
    /// Bounds memory: the XML is built whole before the window is cut from it.
    private static let binaryPlistExpandedLimit = 32 * 1024 * 1024
    /// Only snap a cut to a line break this close; further means minified, and
    /// snapping would leave just the licence comment.
    static let raggedEdgeBytes = 4 * 1024
    /// Longest line laid out unwrapped, in UTF-16 units.
    static let wrapLineLength = 10_000
    /// TextKit typesets a paragraph in one piece on the main thread (~5 ms per
    /// thousand characters), so longer lines are cut.
    static let maxLineLength = 20_000

    public init(url: URL) throws {
        let name = url.lastPathComponent

        // Binary, ubiquitous, and would otherwise be sniffed in every folder.
        guard name != ".DS_Store" else { throw QLAllError.unsupported(name) }

        let size = try TextFileReader.fileSize(of: url)
        guard size > 0 else { throw QLAllError.empty }

        let spec = Languages.spec(forFileNamed: name)
        let isLog = Self.looksLikeLog(url: url, spec: spec)

        // Logs are read from the end, source from the top. The ragged edge is
        // trimmed on bytes before decoding: half a UTF-8 sequence poisons the
        // whole decode.
        var data: Data
        var truncated = false
        if size > Self.windowBytes {
            truncated = true
            data = isLog
                ? Self.trimmingRaggedStart(try TextFileReader.tail(of: url, count: Self.windowBytes))
                : Self.trimmingRaggedEnd(try TextFileReader.head(of: url, count: Self.windowBytes))
        } else {
            data = try TextFileReader.data(at: url, limit: Self.sizeLimit)
        }

        // Show binary plists as XML. Read whole (the window would cut mid-
        // structure); the XML is capped because shared references expand, so a
        // small crafted file could grow without bound.
        if data.starts(with: Self.binaryPlistMagic), size <= Self.binaryPlistLimit {
            let whole = truncated ? try TextFileReader.data(at: url, limit: Self.binaryPlistLimit) : data
            if let object = try? PropertyListSerialization.propertyList(from: whole, format: nil),
               Self.expandedNodeCount(object, within: 200_000,
                                      bytes: Self.binaryPlistExpandedLimit) != nil,
               let xml = try? PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0) {
                if xml.count > Self.windowBytes {
                    data = Self.trimmingRaggedEnd(xml.prefix(Self.windowBytes))
                    truncated = true
                } else {
                    data = xml
                    truncated = false
                }
            }
        }

        guard Self.looksTextual(data) else { throw QLAllError.notText }

        let decoded = try TextFileReader.decode(data, legacy: .windowsCP1252)
        let (body, longestLine) = Self.shorteningLongLines(decoded.text)

        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw QLAllError.empty
        }

        self.text = body
        self.encoding = decoded.encoding
        self.isTruncated = truncated
        self.wrapsLongLines = longestLine > Self.wrapLineLength
        self.lineCount = Self.countLines(body)

        if isLog {
            self.mode = .log
            self.languageName = "Log"
        } else if let spec {
            self.mode = .language(spec)
            self.languageName = spec.name
        } else {
            self.mode = .plain
            let ext = url.pathExtension.uppercased()
            self.languageName = ext.isEmpty ? "Text" : ext
        }
    }

    /// Counts LF, CRLF and lone CR as one break each. Works on UTF-8 bytes
    /// because Swift treats `\r\n` as one grapheme not equal to `"\n"`.
    static func countLines(_ text: String) -> Int {
        var count = 1
        var previousWasCR = false
        for byte in text.utf8 {
            switch byte {
            case 0x0A:
                if !previousWasCR { count += 1 }
                previousWasCR = false
            case 0x0D:
                count += 1
                previousWasCR = true
            default:
                previousWasCR = false
            }
        }
        return count
    }

    /// How many nodes `plist` has once every shared reference is spelled
    /// out — what XML serialisation will produce — or `nil` past `budget`
    /// nodes, `byteBudget` bytes of XML, or 64 levels deep.
    private static func expandedNodeCount(_ plist: Any, within budget: Int,
                                          bytes byteBudget: Int) -> Int? {
        var count = 0
        var bytes = 0
        func visit(_ node: Any, depth: Int) -> Bool {
            count += 1
            // Upper bound: tags and indentation, 5 bytes per UTF-16 unit
            // (`&amp;`), base64 with line breaks at 3 per byte.
            bytes += 96
            if let string = node as? NSString {
                bytes += string.length * 5
            } else if let data = node as? NSData {
                bytes += data.length * 3
            }
            guard count <= budget, bytes <= byteBudget, depth <= 64 else { return false }
            if let array = node as? [Any] {
                return array.allSatisfy { visit($0, depth: depth + 1) }
            }
            if let dictionary = node as? [String: Any] {
                return dictionary.allSatisfy { key, value in
                    bytes += (key as NSString).length * 5
                    return visit(value, depth: depth + 1)
                }
            }
            return true
        }
        return visit(plist, depth: 0) ? count : nil
    }

    // MARK: Window edges and long lines

    /// Like `TextFileReader.droppingRaggedLastLine`, but only snaps to a line
    /// break within the last `raggedEdgeBytes`.
    static func trimmingRaggedEnd(_ data: Data) -> Data {
        // UTF-16 keeps the shared rule: its cut has to stay on a code unit.
        if let bom = TextFileReader.unicodeBOM(data), bom.encoding != .utf8 {
            return TextFileReader.droppingRaggedLastLine(data)
        }
        let edge = TextFileReader.droppingRaggedLastLine(data.suffix(raggedEdgeBytes))
        return data.prefix(upTo: edge.endIndex)
    }

    static func trimmingRaggedStart(_ data: Data) -> Data {
        let edge = TextFileReader.droppingRaggedFirstLine(data.prefix(raggedEdgeBytes))
        return data.suffix(from: edge.startIndex)
    }

    /// Cuts lines longer than `limit` UTF-16 units; returns the longest left.
    static func shorteningLongLines(_ text: String,
                                    limit: Int = maxLineLength) -> (text: String, longest: Int) {
        let source = text as NSString
        var longest = 0
        var shortened: NSMutableString?
        var copied = 0
        var location = 0
        while location < source.length {
            var start = 0, end = 0, contentsEnd = 0
            source.getParagraphStart(&start, end: &end, contentsEnd: &contentsEnd,
                                     for: NSRange(location: location, length: 0))
            if contentsEnd - start > limit {
                // On a grapheme boundary, so an emoji is not split in half.
                let cut = max(start, source.rangeOfComposedCharacterSequence(at: start + limit).location)
                let output = shortened ?? NSMutableString()
                output.append(source.substring(with: NSRange(location: copied, length: cut - copied)))
                output.append(" … (\(Human.integer(contentsEnd - cut)) more characters on this line)")
                copied = contentsEnd
                shortened = output
                longest = max(longest, cut - start)
            } else {
                longest = max(longest, contentsEnd - start)
            }
            guard end > location else { break }
            location = end
        }
        guard let shortened else { return (text, longest) }
        shortened.append(source.substring(from: copied))
        return (shortened as String, longest)
    }

    // MARK: Detection

    private static func looksLikeLog(url: URL, spec: LanguageSpec?) -> Bool {
        guard spec == nil else { return false }
        // `.log.` also catches rotated logs: app.log.1, app.log.2026-07-27.
        return ["log", "out", "err", "trace", "syslog", "audit"].contains(url.pathExtension.lowercased())
            || url.lastPathComponent.lowercased().contains(".log.")
    }

    /// Binary sniff: any NUL (except BOM-marked UTF-16) or too many control
    /// characters in the first 4 KB.
    static func looksTextual(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }

        if TextFileReader.unicodeBOM(data) != nil { return true }

        let sample = data.prefix(4096)
        guard !sample.contains(0) else { return false }
        let controls = sample.count { byte in
            switch byte {
            case 0x09, 0x0A, 0x0C, 0x0D, 0x1B: false
            case ..<0x20: true
            default: false
            }
        }
        // 1 in 20 tolerates ANSI-escaped console dumps but rejects a JPEG.
        return controls * 20 < sample.count
    }
}
