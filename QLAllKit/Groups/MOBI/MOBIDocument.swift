import Foundation

/// A parsed Mobipocket / KF8 (`.mobi`, `.azw`, `.azw3`, `.prc`) book.
///
/// This is a from-scratch reader for the Palm Database container that every
/// Kindle-era book format is built on (§9.9 of docs/08-CONTINUATION-PLAN.md —
/// the user explicitly chose a small dependency-free parser over linking
/// libmobi). It covers exactly the pieces needed for a Quick Look preview and
/// thumbnail:
///
/// 1. The Palm Database (PDB) record table.
/// 2. Record 0's PalmDOC + MOBI headers, for text/cover layout and metadata
///    offsets.
/// 3. EXTH metadata (author, publisher, description, cover record index).
/// 4. PalmDOC LZ77 decompression of the text records into raw (X)HTML, which
///    is then handed to the *existing* `XHTMLAttributedBuilder` — there is no
///    new HTML-to-attributed-string logic here, only bytes-in/bytes-out.
///
/// What it deliberately does **not** do: parse a table of contents/NCX-style
/// index, follow KF8's separate flow/resource records beyond the first
/// PalmDOC text stream, or decode HUFF/CDIC or DRM-protected books. Those
/// cases degrade to metadata + cover with `isReadable == false` rather than
/// crashing or producing garbage — see the doc comment on `htmlText`.
public struct MOBIDocument: Sendable {

    /// Empty when the book carries no title of its own — the Quick Look
    /// panel already shows the file name, so we never fall back to it.
    public let title: String
    public let authors: [String]
    public let publisher: String?
    public let bookDescription: String?
    public let isbn: String?
    public let publishedDate: String?

    /// Raw cover image bytes (JPEG/PNG), if a cover record could be located.
    public let coverImage: Data?

    /// Decompressed (X)HTML for the whole book, normalised to UTF-8. Empty
    /// when the book uses HUFF/CDIC compression or is DRM-protected — in
    /// that case `isReadable` is `false` and the caller should show a
    /// "content not readable" message instead of an empty reading pane.
    public let htmlText: Data

    /// `false` for HUFF/CDIC-compressed or DRM-protected books: metadata and
    /// cover are still valid, but there is no text to show.
    public let isReadable: Bool

    /// The header declares encryption (Kindle or Mobipocket DRM), which is
    /// why there is no text; otherwise an unreadable book is a compression
    /// this decoder lacks.
    public let isProtected: Bool

    /// Mobipocket books are almost always tiny (a few MB of text plus one
    /// cover image); this just keeps a single hostile file from ballooning
    /// memory the way a 64 MB+ limit would for the Code group's plain text.
    public static let sizeLimit = 128 * 1024 * 1024

    /// Most decompressed text kept. The header's `textLength` is only a
    /// claim, and PalmDOC expands fivefold; a complete-works omnibus is
    /// around 10 MB of markup.
    static let textLimit = 32 * 1024 * 1024
    /// EXTH records walked, authors kept, and the longest title or metadata
    /// value decoded. A real book has a few dozen records of a few hundred
    /// bytes; a crafted header can declare millions of either.
    static let exthRecordLimit = 1024
    static let authorLimit = 64
    static let metadataLimit = 64 * 1024
    /// Largest cover record copied out. Covers are a few megabytes at most.
    static let coverLimit = 32 * 1024 * 1024
    /// A UTF-8 book is repaired rather than re-read as Windows-1252 while
    /// fewer than one byte sequence in this many is invalid.
    static let repairableDamage = 256

    /// `includeText: false` skips decompressing the book, for callers that
    /// only want the metadata and cover (the thumbnail).
    public init(url: URL, includeText: Bool = true) throws {
        let data = try TextFileReader.data(at: url, limit: Self.sizeLimit)
        guard data.count > 78 else {
            throw QLAllError.malformed("file too small to be a Palm database")
        }

        guard let numRecords = data.be16(at: 76), numRecords > 0 else {
            throw QLAllError.empty
        }

        // MARK: PDB record table

        var offsets: [Int] = []
        offsets.reserveCapacity(Int(numRecords))
        for i in 0..<Int(numRecords) {
            guard let recordOffset = data.be32(at: 78 + i * 8) else {
                throw QLAllError.malformed("truncated Palm database record list")
            }
            offsets.append(Int(recordOffset))
        }

        func recordRange(_ index: Int) -> Range<Int>? {
            guard index >= 0, index < offsets.count else { return nil }
            let start = offsets[index]
            let end = index + 1 < offsets.count ? offsets[index + 1] : data.count
            guard start >= 0, end <= data.count, start <= end else { return nil }
            return start..<end
        }

        guard let rec0Range = recordRange(0), rec0Range.count >= 16 else {
            throw QLAllError.malformed("missing or truncated record 0")
        }
        let rec0Offset = rec0Range.lowerBound

        // MARK: PalmDOC header (record 0, first 16 bytes)

        guard let compression = data.be16(at: rec0Offset),
              let textLength = data.be32(at: rec0Offset + 4),
              let recordCount = data.be16(at: rec0Offset + 8),
              let recordSize = data.be16(at: rec0Offset + 10),
              let encryptionType = data.be16(at: rec0Offset + 12)
        else {
            throw QLAllError.malformed("truncated PalmDOC header")
        }

        // MARK: MOBI header + EXTH (optional — a bare PalmDOC file has neither)

        let mobiStart = rec0Offset + 16
        var title = ""
        var authors: [String] = []
        var publisher: String?
        var bookDescription: String?
        var isbn: String?
        var publishedDate: String?
        var firstImageIndex = -1
        var coverIndexFromEXTH: Int?
        var textEncoding: UInt32? // only a MOBI header declares one

        if mobiStart + 4 <= data.count,
           data.subdata(in: mobiStart..<mobiStart + 4) == Data("MOBI".utf8),
           let headerLength = data.be32(at: mobiStart + 4)
        {
            textEncoding = data.be32(at: mobiStart + 12)
            let fullNameOffset = data.be32(at: mobiStart + 0x44).map(Int.init)
            let fullNameLength = data.be32(at: mobiStart + 0x48).map(Int.init)
            firstImageIndex = data.be32(at: mobiStart + 0x5C).map(Int.init) ?? -1
            let exthFlags = data.be32(at: mobiStart + 0x70) ?? 0

            if let fnOffset = fullNameOffset, let fnLength = fullNameLength,
               fnLength > 0, fnLength <= Self.metadataLimit {
                let start = rec0Offset + fnOffset
                let end = start + fnLength
                if start >= 0, end <= data.count, start <= end {
                    title = Self.string(data.subdata(in: start..<end))
                }
            }

            // Bit 0x40 of exthFlags: an EXTH header immediately follows the
            // MOBI header (at mobiStart + headerLength).
            if exthFlags & 0x40 != 0 {
                let exthStart = mobiStart + Int(headerLength)
                if exthStart + 12 <= data.count,
                   data.subdata(in: exthStart..<exthStart + 4) == Data("EXTH".utf8),
                   let exthRecordCount = data.be32(at: exthStart + 8)
                {
                    var cursor = exthStart + 12
                    for _ in 0..<min(exthRecordCount, UInt32(Self.exthRecordLimit)) {
                        guard let type = data.be32(at: cursor),
                              let length = data.be32(at: cursor + 4),
                              length >= 8
                        else { break }
                        let payloadStart = cursor + 8
                        let payloadEnd = cursor + Int(length)
                        guard payloadEnd <= data.count, payloadStart <= payloadEnd else { break }
                        // An oversized value is skipped rather than cut: half
                        // a UTF-8 sequence would decode as mojibake.
                        guard payloadEnd - payloadStart <= Self.metadataLimit else {
                            cursor = payloadEnd
                            continue
                        }
                        let payload = data.subdata(in: payloadStart..<payloadEnd)

                        switch type {
                        case 100:
                            let author = Self.string(payload)
                            if !author.isEmpty, authors.count < Self.authorLimit { authors.append(author) }
                        case 101:
                            publisher = Self.string(payload)
                        case 103:
                            bookDescription = Self.string(payload)
                        case 104:
                            isbn = Self.string(payload)
                        case 106:
                            publishedDate = Self.string(payload)
                        case 201:
                            if let value = Self.beUInt(payload) {
                                coverIndexFromEXTH = Int(value)
                            }
                        default:
                            break
                        }
                        cursor = payloadEnd
                    }
                }
            }
        }

        if title.isEmpty {
            let nameBytes = data.subdata(in: 0..<min(32, data.count))
            if let nul = nameBytes.firstIndex(of: 0) {
                title = Self.string(nameBytes[..<nul])
            } else {
                title = Self.string(nameBytes)
            }
        }

        // MARK: Cover image

        // Prefer EXTH 201 (an offset added to firstImageIndex); when absent,
        // firstImageIndex itself is the cover in practice — verified against
        // a real calibre-generated .azw3 that carries no EXTH 201 record at
        // all but whose firstImageIndex record is a valid PNG cover.
        var coverImage: Data?
        let resolvedCoverIndex: Int? = {
            if let offset = coverIndexFromEXTH, firstImageIndex >= 0 { return firstImageIndex + offset }
            return firstImageIndex >= 0 ? firstImageIndex : nil
        }()
        if let index = resolvedCoverIndex, let range = recordRange(index),
           !range.isEmpty, range.count <= Self.coverLimit {
            coverImage = data.subdata(in: range)
        }

        // MARK: Text decompression

        var htmlText = Data()
        var isReadable = false
        // 1 is uncompressed and 2 is PalmDOC; 17480 is HUFF/CDIC, and any
        // other value is a format this decoder does not know — showing its
        // bytes as text would be garbage.
        let isKnownCompression = compression == 1 || compression == 2
        let isEncrypted = encryptionType != 0

        if includeText, isKnownCompression, !isEncrypted, recordCount > 0 {
            // textLength is a 32-bit claim from the file; the records it can
            // actually come from bound it far more tightly.
            var remaining = min(Int(textLength), Int(recordCount) * Int(recordSize),
                                data.count * 8, Self.textLimit)
            var buffer = Data()
            buffer.reserveCapacity(remaining)

            for i in 1...Int(recordCount) {
                guard remaining > 0, let range = recordRange(i) else { break }
                // The most this record may contribute, decided before any of
                // it is copied or expanded. PalmDOC's worst case is a
                // one-byte literal run, two input bytes per output byte, so
                // nothing past twice the limit can be text.
                let limit = min(Int(recordSize), remaining)
                let raw = [UInt8](data[range].prefix(compression == 2 ? limit * 2 + 16 : limit))
                let decompressed: [UInt8] = compression == 2 ? Self.depalmdoc(raw, limit: limit) : raw
                // Every record's naive decode can carry a few bytes of
                // trailing garbage from "extra flags" data this simple
                // decoder does not parse (multibyte-char continuation
                // markers, index entries). Clamping to the header's
                // recordSize and the still-remaining textLength discards
                // exactly that garbage without needing to understand it.
                let take = min(decompressed.count, limit)
                guard take > 0 else { break }
                buffer.append(contentsOf: decompressed.prefix(take))
                remaining -= take
            }

            if !buffer.isEmpty {
                htmlText = Self.normalizeToUTF8(buffer, textEncoding: textEncoding)
                isReadable = true
            }
        }

        self.title = title
        self.authors = authors
        self.publisher = publisher
        self.bookDescription = bookDescription
        self.isbn = isbn
        self.publishedDate = publishedDate
        self.coverImage = coverImage
        self.htmlText = htmlText
        self.isReadable = isReadable
        self.isProtected = isEncrypted
    }

    /// What to say in place of the text when there is none to show.
    public var unreadableReason: String {
        isProtected
            ? "This book is copy-protected, so its text can't be shown."
            : "This book's text is packed in a way this preview doesn't read."
    }

    public var summary: String {
        var parts: [String] = []
        if !authors.isEmpty { parts.append(authors.joined(separator: ", ")) }
        if let publisher, !publisher.isEmpty { parts.append(publisher) }
        if !isReadable { parts.append(isProtected ? "copy-protected" : "text couldn't be extracted") }
        return Human.fields(parts)
    }

    // MARK: PalmDOC LZ77

    /// Decompresses one PalmDOC-compressed (type 2) text record, stopping
    /// once `limit` bytes are out (the last token may run a few bytes over).
    ///
    /// Validated byte-for-byte against a real calibre-generated `.azw3` test
    /// file: reconstructs the exact original (X)HTML including embedded CSS.
    static func depalmdoc(_ buf: [UInt8], limit: Int) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(limit + 16)
        var i = 0
        let n = buf.count
        while i < n, out.count < limit {
            let c = buf[i]
            i += 1
            if c == 0 {
                out.append(0)
            } else if c <= 8 {
                // A count 1...8: copy that many literal bytes verbatim.
                let end = min(i + Int(c), n)
                out.append(contentsOf: buf[i..<end])
                i = end
            } else if c <= 0x7F {
                out.append(c)
            } else if c <= 0xBF {
                // 2-byte back-reference: 11-bit distance + 3-bit length (+3).
                guard i < n else { break }
                let c2 = buf[i]
                i += 1
                let combined = (UInt16(c) << 8) | UInt16(c2)
                let distance = Int((combined >> 3) & 0x7FF)
                let length = Int(combined & 0x7) + 3
                guard distance > 0 else { continue }
                let start = out.count - distance
                guard start >= 0 else { continue }
                for j in 0..<length {
                    let idx = start + j
                    guard idx < out.count else { break }
                    out.append(out[idx])
                }
            } else {
                // 0xC0...0xFF: a space followed by (c XOR 0x80) as a literal.
                out.append(0x20)
                out.append(c ^ 0x80)
            }
        }
        return out
    }

    // MARK: Small binary helpers

    /// Decodes a UTF-8 or Windows-1252 byte string, trimming trailing NULs.
    private static func string(_ data: Data) -> String {
        let trimmed = data.reversed().drop { $0 == 0 }.reversed()
        let bytes = Data(trimmed)
        return String(data: bytes, encoding: .utf8)
            ?? String(data: bytes, encoding: .windowsCP1252)
            ?? ""
    }

    /// Re-encodes the decompressed text stream to UTF-8 so the downstream
    /// XML parser (which assumes UTF-8 absent a BOM/declaration) sees
    /// consistent bytes regardless of the book's declared `textEncoding`.
    private static func normalizeToUTF8(_ raw: Data, textEncoding: UInt32?) -> Data {
        if textEncoding == 1252, let string = String(data: raw, encoding: .windowsCP1252) {
            return Data(string.utf8)
        }
        // Valid UTF-8 already is the result; no second copy.
        if String(data: raw, encoding: .utf8) != nil { return raw }
        // The header says UTF-8 and the bytes nearly are: one bad sequence
        // must not turn every accented letter in the book into mojibake.
        // Plenty of bad ones means the header is wrong, as before.
        if textEncoding == 65001 {
            let repaired = String(decoding: raw, as: UTF8.self)
            let damage = repaired.unicodeScalars.lazy.filter { $0 == "\u{FFFD}" }.count
            if damage * Self.repairableDamage <= raw.count { return Data(repaired.utf8) }
        }
        if let string = String(data: raw, encoding: .windowsCP1252) { return Data(string.utf8) }
        return raw
    }

    /// Reads a big-endian unsigned integer from a 1-4 byte EXTH payload.
    private static func beUInt(_ data: Data) -> UInt32? {
        guard (1...4).contains(data.count) else { return nil }
        var value: UInt32 = 0
        for byte in data { value = (value << 8) | UInt32(byte) }
        return value
    }
}

private extension Data {
    /// Big-endian UInt16 at an absolute byte offset from the start of `self`.
    func be16(at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= count else { return nil }
        let base = startIndex + offset
        return (UInt16(self[base]) << 8) | UInt16(self[base + 1])
    }

    /// Big-endian UInt32 at an absolute byte offset from the start of `self`.
    func be32(at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= count else { return nil }
        let base = startIndex + offset
        return (UInt32(self[base]) << 24)
            | (UInt32(self[base + 1]) << 16)
            | (UInt32(self[base + 2]) << 8)
            | UInt32(self[base + 3])
    }
}
