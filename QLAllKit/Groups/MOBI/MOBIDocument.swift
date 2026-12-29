import Foundation

/// A Mobipocket / KF8 (`.mobi`, `.azw`, `.azw3`, `.prc`) book: PDB record table,
/// PalmDOC + MOBI headers, EXTH metadata and PalmDOC LZ77 text.
/// No TOC, KF8 flow records, HUFF/CDIC or DRM: those degrade to metadata + cover.
public struct MOBIDocument: Sendable {

    /// No file-name fallback: the Quick Look panel already shows it.
    public let title: String
    public let authors: [String]
    public let publisher: String?
    public let bookDescription: String?
    public let isbn: String?
    public let publishedDate: String?

    public let coverImage: Data?

    /// UTF-8; empty for HUFF/CDIC-compressed or DRM-protected books.
    public let htmlText: Data

    public var isReadable: Bool { !htmlText.isEmpty }

    /// Otherwise an unreadable book uses a compression this decoder lacks.
    public let isProtected: Bool

    /// Real books are a few MB; this keeps a hostile file from ballooning memory.
    public static let sizeLimit = 128 * 1024 * 1024

    /// `textLength` is only a claim and PalmDOC expands fivefold; an omnibus is ~10 MB.
    static let textLimit = 32 * 1024 * 1024
    /// A crafted header can declare millions of records or huge values.
    static let exthRecordLimit = 1024
    static let authorLimit = 64
    static let metadataLimit = 64 * 1024
    static let coverLimit = 32 * 1024 * 1024
    /// UTF-8 is repaired, not re-read as Windows-1252, while under 1 in this many sequences is bad.
    static let repairableDamage = 256

    public init(url: URL, includeText: Bool = true) throws {
        let data = try TextFileReader.data(at: url, limit: Self.sizeLimit)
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
            guard end <= data.count, start <= end else { return nil }
            return start..<end
        }

        guard let rec0Range = recordRange(0) else {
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
                if end <= data.count {
                    title = Self.string(data.subdata(in: start..<end))
                }
            }

            // Bit 0x40: an EXTH header follows at mobiStart + headerLength.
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
                        // Skipped, not cut: half a UTF-8 sequence decodes as mojibake.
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
                            if (1...4).contains(payload.count) {
                                coverIndexFromEXTH = payload.reduce(0) { $0 << 8 | Int($1) }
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
            title = Self.string(data.prefix(32).prefix { $0 != 0 })
        }

        // MARK: Cover image

        // EXTH 201 is an offset from firstImageIndex; without it (calibre .azw3),
        // firstImageIndex itself is the cover in practice.
        var coverImage: Data?
        let resolvedCoverIndex = firstImageIndex >= 0 ? firstImageIndex + (coverIndexFromEXTH ?? 0) : nil
        if let index = resolvedCoverIndex, let range = recordRange(index),
           !range.isEmpty, range.count <= Self.coverLimit {
            coverImage = data.subdata(in: range)
        }

        // MARK: Text decompression

        var htmlText = Data()
        // 1 = uncompressed, 2 = PalmDOC, 17480 = HUFF/CDIC (unsupported).
        let isKnownCompression = compression == 1 || compression == 2
        let isEncrypted = encryptionType != 0

        if includeText, isKnownCompression, !isEncrypted, recordCount > 0 {
            // textLength is an untrusted 32-bit claim; the record count bounds it tighter.
            var remaining = min(Int(textLength), Int(recordCount) * Int(recordSize),
                                data.count * 8, Self.textLimit)
            var buffer = Data()
            buffer.reserveCapacity(remaining)

            for i in 1...Int(recordCount) {
                guard remaining > 0, let range = recordRange(i) else { break }
                // PalmDOC's worst case is two input bytes per output byte, so
                // nothing past twice the limit can be text.
                let limit = min(Int(recordSize), remaining)
                let raw = [UInt8](data[range].prefix(compression == 2 ? limit * 2 + 16 : limit))
                let decompressed: [UInt8] = compression == 2 ? Self.depalmdoc(raw, limit: limit) : raw
                // Clamping drops the trailing "extra flags" bytes (multibyte markers,
                // index entries) this decoder does not parse.
                let take = min(decompressed.count, limit)
                guard take > 0 else { break }
                buffer.append(contentsOf: decompressed.prefix(take))
                remaining -= take
            }

            if !buffer.isEmpty {
                htmlText = Self.normalizeToUTF8(buffer, textEncoding: textEncoding)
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
        self.isProtected = isEncrypted
    }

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

    /// Stops once `limit` bytes are out; the last token may run a few bytes over.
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

    /// Decodes a UTF-8 or Windows-1252 byte string, trimming trailing NULs.
    private static func string(_ data: Data) -> String {
        let trimmed = data.reversed().drop { $0 == 0 }.reversed()
        let bytes = Data(trimmed)
        return String(data: bytes, encoding: .utf8)
            ?? String(data: bytes, encoding: .windowsCP1252)
            ?? ""
    }

    /// The XML parser assumes UTF-8 absent a BOM or declaration.
    private static func normalizeToUTF8(_ raw: Data, textEncoding: UInt32?) -> Data {
        if textEncoding == 1252, let string = String(data: raw, encoding: .windowsCP1252) {
            return Data(string.utf8)
        }
        if String(data: raw, encoding: .utf8) != nil { return raw }
        // Nearly-valid UTF-8 is repaired so one bad sequence doesn't mojibake the whole book;
        // many bad ones mean the header is wrong.
        if textEncoding == 65001 {
            let repaired = String(decoding: raw, as: UTF8.self)
            let damage = repaired.unicodeScalars.lazy.filter { $0 == "\u{FFFD}" }.count
            if damage * Self.repairableDamage <= raw.count { return Data(repaired.utf8) }
        }
        if let string = String(data: raw, encoding: .windowsCP1252) { return Data(string.utf8) }
        return raw
    }
}

private extension Data {
    func be16(at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= count else { return nil }
        let base = startIndex + offset
        return (UInt16(self[base]) << 8) | UInt16(self[base + 1])
    }

    func be32(at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= count else { return nil }
        let base = startIndex + offset
        return (UInt32(self[base]) << 24)
            | (UInt32(self[base + 1]) << 16)
            | (UInt32(self[base + 2]) << 8)
            | UInt32(self[base + 3])
    }
}
