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
    /// Language name for the header, or the file's extension in caps.
    public let languageName: String

    /// Beyond this a preview stops being a preview. Big files are read from
    /// the end instead (see below), so nothing is ever refused for size alone
    /// unless it is genuinely enormous.
    public static let sizeLimit = 64 * 1024 * 1024
    /// How much of a large file to actually render.
    public static let windowBytes = 512 * 1024
    /// `bplist00`
    private static let binaryPlistMagic: [UInt8] = [0x62, 0x70, 0x6C, 0x69, 0x73, 0x74, 0x30, 0x30]
    /// Largest binary plist converted to XML.
    private static let binaryPlistLimit = 4 * 1024 * 1024

    public init(url: URL) throws {
        let name = url.lastPathComponent

        // `.DS_Store` is binary, ubiquitous, and would otherwise be sniffed on
        // every folder the user opens.
        guard name != ".DS_Store" else { throw QLAllError.unsupported(name) }

        let size = try TextFileReader.fileSize(of: url)
        guard size > 0 else { throw QLAllError.empty }
        guard size <= Self.sizeLimit else {
            throw QLAllError.fileTooLarge(actual: size, limit: Self.sizeLimit)
        }

        let spec = Languages.spec(forFileNamed: name)
        let isLog = Self.looksLikeLog(name: name, spec: spec)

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
                ? TextFileReader.droppingRaggedFirstLine(
                    try TextFileReader.tail(of: url, count: Self.windowBytes))
                : TextFileReader.droppingRaggedLastLine(
                    try TextFileReader.head(of: url, count: Self.windowBytes))
        } else {
            data = try TextFileReader.data(at: url, limit: Self.sizeLimit)
        }

        // A binary property list is text that happens to be stored packed.
        // Xcode's own Quick Look shows the XML; so do we, rather than
        // failing the sniff below and handing the file back.
        //
        // The window would cut a bigger bplist mid-structure, so it is read
        // whole up to its own limit. The XML is capped too: a bplist can
        // reference one object many times, and XML spells out every
        // reference, so a small crafted file can expand without bound.
        if data.starts(with: Self.binaryPlistMagic), size <= Self.binaryPlistLimit {
            let whole = truncated ? try TextFileReader.data(at: url, limit: Self.binaryPlistLimit) : data
            if let object = try? PropertyListSerialization.propertyList(from: whole, format: nil),
               Self.expandedNodeCount(object, within: 200_000) != nil,
               let xml = try? PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0) {
                if xml.count > Self.windowBytes {
                    data = TextFileReader.droppingRaggedLastLine(xml.prefix(Self.windowBytes))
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
        let body = decoded.text

        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw QLAllError.empty
        }

        self.text = body
        self.encoding = decoded.encoding
        self.isTruncated = truncated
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
    /// or 64 levels deep.
    private static func expandedNodeCount(_ plist: Any, within budget: Int) -> Int? {
        var count = 0
        func visit(_ node: Any, depth: Int) -> Bool {
            count += 1
            guard count <= budget, depth <= 64 else { return false }
            if let array = node as? [Any] {
                return array.allSatisfy { visit($0, depth: depth + 1) }
            }
            if let dictionary = node as? [String: Any] {
                return dictionary.values.allSatisfy { visit($0, depth: depth + 1) }
            }
            return true
        }
        return visit(plist, depth: 0) ? count : nil
    }

    // MARK: Detection

    private static func looksLikeLog(name: String, spec: LanguageSpec?) -> Bool {
        // A recognised language wins: `install.log` is a log, but `build.sh`
        // stays shell even if it happens to be named like one.
        if spec != nil { return false }
        let lowered = name.lowercased()
        let extensions = ["log", "out", "err", "trace", "syslog", "audit"]
        if extensions.contains((lowered as NSString).pathExtension) { return true }
        // Rotated logs: app.log.1, app.log.2026-07-27, app.log.gz is not text.
        if lowered.contains(".log.") { return true }
        return false
    }

    /// Heuristic binary check over the first few kilobytes.
    ///
    /// A NUL byte is the classic tell — no text encoding we handle produces one
    /// mid-stream except UTF-16, which announces itself with a BOM. Beyond that
    /// we count control characters: real text has newlines and tabs and very
    /// little else below 0x20.
    static func looksTextual(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }

        let prefix = data.prefix(4096)

        // UTF-16 and UTF-32 BOMs are legitimate and full of NULs.
        let bytes = Array(prefix)
        if bytes.count >= 2 {
            let bom = (bytes[0], bytes[1])
            if bom == (0xFF, 0xFE) || bom == (0xFE, 0xFF) { return true }
        }
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            return true
        }

        var controls = 0
        for byte in bytes {
            if byte == 0 { return false }
            if byte < 0x20, byte != 0x09, byte != 0x0A, byte != 0x0D, byte != 0x0C,
               byte != 0x1B {
                controls += 1
            }
        }
        // One in twenty is generous enough for ANSI-escaped console dumps and
        // strict enough to reject a JPEG, whose high-entropy bytes trip it
        // almost immediately.
        return controls * 20 < bytes.count
    }
}
