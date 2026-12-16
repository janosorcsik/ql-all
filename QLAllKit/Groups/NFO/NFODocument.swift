import Foundation

/// A parsed `.nfo` / `.diz` file: CP437 ASCII art as plain lines.
///
/// `Sendable` on purpose. The preview path turns this into an `NSAttributedString`
/// on the main actor; the thumbnail path draws it with CoreText on a background
/// thread. Sharing the parse keeps the two outputs identical.
public struct NFODocument: Sendable {

    /// Content lines, trailing blank lines removed, tabs expanded.
    public let lines: [String]

    /// The encoding the bytes were decoded with. Almost always CP437.
    public let encoding: String.Encoding

    /// Metadata from a trailing SAUCE record, when present.
    public let sauce: SauceRecord?

    /// The widest line in characters — the grid the art was authored for.
    public var columns: Int { lines.reduce(0) { max($0, $1.count) } }

    /// Preview files above this are almost certainly not ASCII art.
    public static let sizeLimit = 4 * 1024 * 1024

    /// Reads and decodes a file.
    public init(url: URL) throws {
        var data = try TextFileReader.data(at: url, limit: Self.sizeLimit)

        let sauce = SauceRecord(trailing: data)
        if let range = sauce?.byteRange {
            data = data.prefix(range.lowerBound)
        }
        self.sauce = sauce

        // DOS text conventionally ends with a Ctrl-Z (0x1A) end-of-file marker.
        // Left in place it renders as a stray → glyph.
        if let eof = data.lastIndex(of: 0x1A), eof >= data.count - 2 {
            data = data.prefix(eof)
        }

        var (text, encoding) = try TextFileReader.decode(data, legacy: TextFileReader.cp437)
        if encoding == TextFileReader.cp437, let mixed = Self.decodeCP437WithCP1250Letters(data) {
            text = mixed
        }
        self.encoding = encoding

        let raw = TextFileReader.lines(text)
        self.lines = TextFileReader.trimmingTrailingBlankLines(raw.map { Self.expandTabs($0) })
    }

    /// Hungarian scene NFOs often mix two codepages: the art is CP437, but the
    /// text was typed in Windows-1250 (`v\xE9gs\xF5` for "végső"). Decoded as pure
    /// CP437 the accents come out as Greek and maths symbols.
    ///
    /// Only taken when a byte that is a Hungarian vowel in 1250 sits between two
    /// ASCII letters (in CP437 that would be φ or ⌠ inside a word, which real
    /// art never does) and no CP437 accented letter (0x80–0xAF) sits in a word.
    /// Then every high byte next to an ASCII letter is read as 1250 and the
    /// rest, the box and block characters, stays CP437.
    static func decodeCP437WithCP1250Letters(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        func isLetter(_ i: Int) -> Bool {
            guard i >= 0, i < bytes.count else { return false }
            let b = bytes[i] | 0x20
            return b >= 0x61 && b <= 0x7A && bytes[i] < 0x80
        }
        func isArt(_ i: Int) -> Bool {
            guard i >= 0, i < bytes.count else { return false }
            return bytes[i] >= 0xB0 && bytes[i] <= 0xDF
        }
        let hungarianVowels: Set<UInt8> = [0xE9, 0xED, 0xF3, 0xF5, 0xF6, 0xFA, 0xFB, 0xFC]
        var triggered = false
        for i in bytes.indices where bytes[i] >= 0x80 {
            let inWord = isLetter(i - 1) && isLetter(i + 1)
            if inWord, bytes[i] <= 0xAF { return nil }
            if inWord, hungarianVowels.contains(bytes[i]) { triggered = true }
        }
        guard triggered else { return nil }

        let cp437 = TextFileReader.cp437
        var out = Data()
        var result = ""
        func flush() {
            if !out.isEmpty { result += String(data: out, encoding: cp437) ?? ""; out.removeAll() }
        }
        for i in bytes.indices {
            let byte = bytes[i]
            let isText = byte >= 0x80
                && (isLetter(i - 1) || isLetter(i + 1))
                && !isArt(i - 1) && !isArt(i + 1)
            if isText {
                flush()
                result += String(data: Data([byte]), encoding: .windowsCP1250) ?? ""
            } else {
                out.append(byte)
            }
        }
        flush()
        return result
    }

    /// Expands tabs to the classic 8-column DOS tab stops.
    ///
    /// A raw tab breaks the character grid, and the art was authored on hardware
    /// where tab stops were every 8 columns.
    static func expandTabs(_ line: String, width: Int = 8) -> String {
        guard line.contains("\t") else { return line }
        var out = ""
        out.reserveCapacity(line.count + width)
        var column = 0
        for character in line {
            if character == "\t" {
                let spaces = width - (column % width)
                out.append(String(repeating: " ", count: spaces))
                column += spaces
            } else {
                out.append(character)
                column += 1
            }
        }
        return out
    }
}

// MARK: - SAUCE

/// A SAUCE (Standard Architecture for Universal Comment Extensions) trailer.
///
/// Scene release art frequently carries one. It is 128 bytes at the very end of
/// the file, optionally preceded by a comment block. Without stripping it the
/// preview shows a line of binary garbage under the artwork.
///
/// Layout (offsets within the 128-byte record):
/// `0 "SAUCE"`, `5 version "00"`, `7 title[35]`, `42 author[20]`,
/// `62 group[20]`, `82 date[8]`, `90 fileSize[4]`, `94 dataType`,
/// `95 fileType`, `96 tInfo1[2]`, `98 tInfo2[2]`, `104 comments`.
public struct SauceRecord: Sendable {
    public let title: String
    public let author: String
    public let group: String
    /// `CCYYMMDD` as authored, or `nil` when blank.
    public let date: String?

    /// Byte range of the record *plus* any comment block, relative to the file.
    let byteRange: Range<Int>

    static let recordSize = 128
    static let commentLineSize = 64
    static let commentHeaderSize = 5  // "COMNT"

    /// Parses a trailing SAUCE record, returning `nil` when there is none.
    init?(trailing data: Data) {
        guard data.count >= Self.recordSize else { return nil }
        let base = data.startIndex + data.count - Self.recordSize
        let record = data[base...]

        guard Self.string(record, offset: 0, length: 5) == "SAUCE" else { return nil }

        title = Self.string(record, offset: 7, length: 35)
        author = Self.string(record, offset: 42, length: 20)
        group = Self.string(record, offset: 62, length: 20)
        let rawDate = Self.string(record, offset: 82, length: 8)
        date = rawDate.isEmpty ? nil : rawDate

        let comments = Int(record[record.startIndex + 104])

        // The comment block sits immediately before the record, headed by "COMNT".
        var start = base
        if comments > 0 {
            let blockSize = Self.commentHeaderSize + comments * Self.commentLineSize
            let candidate = base - blockSize
            if candidate >= data.startIndex,
               Self.string(data[candidate...], offset: 0, length: 5) == "COMNT" {
                start = candidate
            }
        }
        byteRange = (start - data.startIndex)..<(data.count)
    }

    /// Reads a fixed-length, space-padded CP437 field.
    private static func string(_ slice: Data, offset: Int, length: Int) -> String {
        let start = slice.startIndex + offset
        let end = start + length
        guard end <= slice.endIndex else { return "" }
        let bytes = Data(slice[start..<end])
        let text = String(data: bytes, encoding: TextFileReader.cp437)
            ?? String(data: bytes, encoding: .utf8) ?? ""
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\0", with: "")
    }
}
