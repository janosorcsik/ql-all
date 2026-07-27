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

        let (text, encoding) = try TextFileReader.decode(data, legacy: TextFileReader.cp437)
        self.encoding = encoding

        let raw = TextFileReader.lines(text)
        self.lines = TextFileReader.trimmingTrailingBlankLines(raw.map { Self.expandTabs($0) })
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
    /// Number of 64-byte comment lines preceding the record.
    public let commentLines: Int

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
        commentLines = comments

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
            ?? String(decoding: bytes, as: UTF8.self)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\0", with: "")
    }
}

private extension String {
    init(decoding data: Data, as _: UTF8.Type) {
        self = String(data: data, encoding: .utf8) ?? ""
    }
}
