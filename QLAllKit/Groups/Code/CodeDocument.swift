//
//  CodeDocument.swift
//  QLAllKit
//
//  Reads a source file and decides what it is.
//
//  This is also the catch-all group: the preview extension claims
//  public.plain-text, public.text and public.data, so it is offered every file
//  the system has nothing better for — including binaries. The gatekeeping
//  therefore happens here, at runtime, and throwing is the correct response:
//  Quick Look moves on to the next generator when a preview extension fails.
//

import Foundation

public struct CodeDocument: Sendable {

    /// How the body should be highlighted.
    public enum Mode: Sendable {
        case language(LanguageSpec)
        /// Line-oriented log highlighting, which is a different algorithm.
        case log
        /// Readable text we recognise no grammar for. Rendered plain.
        case plain
    }

    public let text: String
    public let mode: Mode
    public let encoding: String.Encoding
    public let lineCount: Int
    /// True when the file was longer than the window and we read the tail.
    public let isTruncated: Bool
    /// True when a line is too long to be worth scrolling sideways through:
    /// the view wraps instead.
    public let wrapsLongLines: Bool
    /// Language name for the header, or the file's extension in caps.
    public let languageName: String

    /// Ceiling for a whole-file read. Only files up to `windowBytes` are read
    /// whole; anything bigger is read through the window, whatever its size,
    /// so nothing is refused for size alone.
    public static let sizeLimit = 64 * 1024 * 1024
    /// How much of a large file to actually render.
    public static let windowBytes = 512 * 1024
    /// `bplist00`
    private static let binaryPlistMagic: [UInt8] = [0x62, 0x70, 0x6C, 0x69, 0x73, 0x74, 0x30, 0x30]
    /// Largest binary plist converted to XML.
    private static let binaryPlistLimit = 4 * 1024 * 1024
    /// Most XML a binary plist may expand to. The XML is built whole before
    /// the window is cut from it, so this is what bounds the memory it takes.
    private static let binaryPlistExpandedLimit = 32 * 1024 * 1024
    /// How near the cut a line break must be for the cut to move to it. A
    /// line of source is shorter than this; when the nearest break is further
    /// away the file is minified, and cutting back to it would leave a
    /// licence comment and nothing else.
    static let raggedEdgeBytes = 4 * 1024
    /// Longest line laid out unwrapped, in UTF-16 units. Nobody scrolls
    /// sideways through more, and every redraw of such a line draws all of it.
    static let wrapLineLength = 10_000
    /// Longest line shown at all. TextKit typesets a paragraph in one piece on
    /// the main thread, at about 5 ms per thousand characters: half a
    /// megabyte on one line held the panel for well over a second.
    static let maxLineLength = 20_000

    public init(url: URL) throws {
        let name = url.lastPathComponent

        // `.DS_Store` is binary, ubiquitous, and would otherwise be sniffed on
        // every folder the user opens.
        guard name != ".DS_Store" else { throw QLAllError.unsupported(name) }

        let size = try TextFileReader.fileSize(of: url)
        guard size > 0 else { throw QLAllError.empty }

        let spec = Languages.spec(forFileNamed: name)
        let isLog = Self.looksLikeLog(url: url, spec: spec)

        // Logs are read from the end: the last thing that happened is what the
        // reader wants, and the interesting part of a crash is always at the
        // bottom. Source files are read from the top for the opposite reason.
        // A tail read almost always starts mid-line; a head read almost always
        // ends mid-line. Trim the ragged edge on the bytes, before decoding —
        // half a token is ugly, but half a UTF-8 sequence poisons the whole
        // decode (see `TextFileReader.droppingRaggedLastLine`).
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

        // A binary property list is text that happens to be stored packed.
        // Xcode's own Quick Look shows the XML; so do we, rather than
        // failing the sniff below and handing the file back.
        //
        // The window would cut a bigger bplist mid-structure, so it is read
        // whole up to its own limit. The XML is capped too, in nodes and in
        // bytes: a bplist can reference one object many times, and XML spells
        // out every reference, so a small crafted file can expand without
        // bound.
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

        // Binary sniff. Throwing hands the file back to the system, which is
        // exactly right: we claimed public.data, we did not promise to render
        // every byte stream on the disk.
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

    /// Lines in `text`, counting LF, CRLF and a lone CR as one break each.
    ///
    /// Counted on UTF-8 bytes, not `Character`s: Swift treats `\r\n` as one
    /// grapheme that is not equal to `"\n"`, so every Windows file used to
    /// report a single line.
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
            // An upper bound, so one string referenced a hundred thousand
            // times counts a hundred thousand times: tags and indentation,
            // five bytes per UTF-16 unit (`&amp;`), base64 with its line
            // breaks at three per byte.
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

    /// `TextFileReader.droppingRaggedLastLine`, but the cut only moves back
    /// to a line break within the last `raggedEdgeBytes`. Without one there,
    /// just the partial trailing character goes.
    static func trimmingRaggedEnd(_ data: Data) -> Data {
        // UTF-16 keeps the shared rule: its cut has to stay on a code unit.
        if let bom = TextFileReader.unicodeBOM(data), bom.encoding != .utf8 {
            return TextFileReader.droppingRaggedLastLine(data)
        }
        let edge = TextFileReader.droppingRaggedLastLine(data.suffix(raggedEdgeBytes))
        return data.prefix(upTo: edge.endIndex)
    }

    /// The tail-read counterpart: forward to a line start, if one is near.
    static func trimmingRaggedStart(_ data: Data) -> Data {
        let edge = TextFileReader.droppingRaggedFirstLine(data.prefix(raggedEdgeBytes))
        return data.suffix(from: edge.startIndex)
    }

    /// Cuts every line longer than `limit` UTF-16 units, says how much of it
    /// is missing, and reports the length of the longest line left.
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
        // A recognised language wins: `install.log` is a log, but `build.sh`
        // stays shell even if it happens to be named like one.
        guard spec == nil else { return false }
        // `.log.` also catches rotated logs: app.log.1, app.log.2026-07-27.
        return ["log", "out", "err", "trace", "syslog", "audit"].contains(url.pathExtension.lowercased())
            || url.lastPathComponent.lowercased().contains(".log.")
    }

    /// Heuristic binary check over the first few kilobytes.
    ///
    /// A NUL byte is the classic tell — no text encoding we handle produces one
    /// mid-stream except UTF-16, which announces itself with a BOM. Beyond that
    /// we count control characters: real text has newlines and tabs and very
    /// little else below 0x20.
    static func looksTextual(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }

        // UTF-16 BOMs are legitimate and full of NULs.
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
        // One in twenty is generous enough for ANSI-escaped console dumps and
        // strict enough to reject a JPEG, whose high-entropy bytes trip it
        // almost immediately.
        return controls * 20 < sample.count
    }
}
