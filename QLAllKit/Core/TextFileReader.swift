import Foundation

/// Reading text files safely inside a Quick Look extension.
///
/// Two concerns drive this type:
///
/// * **Budget.** Quick Look will kill an extension that takes too long. Every
///   group declares a byte limit and we refuse anything above it rather than
///   stalling and getting killed with no preview at all.
/// * **Encoding.** Legacy formats in scope here are not UTF-8: NFO files are
///   CP437, older subtitle files are Windows-1252, and archives carry filenames
///   in whatever the author's codepage was.
public enum TextFileReader {

    /// CP437, the IBM PC OEM codepage. This is what ASCII/ANSI art is drawn in:
    /// bytes 0xB0–0xDF are the shading and box-drawing glyphs.
    public static let cp437 = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue)
        )
    )

    /// Files up to this size are read into memory rather than mapped. A
    /// mapping can fault (SIGBUS, which nothing can catch) when another
    /// process truncates the file while it is being parsed. APFS did not
    /// when tried, but that is the file system's choice, and at these sizes
    /// reading costs nothing. Every text group's limit is below this; only a
    /// large book is still mapped, where reading it whole for a cover would
    /// cost more than the risk is worth.
    static let mappingThreshold = 16 * 1024 * 1024

    /// Reads `url`, refusing files above `limit` bytes.
    ///
    /// Above `mappingThreshold` this uses `mappedIfSafe`, so a large file costs
    /// virtual address space rather than resident memory.
    public static func data(at url: URL, limit: Int) throws -> Data {
        let size = try fileSize(of: url)
        guard size <= limit else {
            throw QLAllError.fileTooLarge(actual: size, limit: limit)
        }
        guard size > 0 else { throw QLAllError.empty }
        let data = try Data(contentsOf: url, options: size > mappingThreshold ? [.mappedIfSafe] : [])
        // The file can grow between the size check and the read.
        guard data.count <= limit else {
            throw QLAllError.fileTooLarge(actual: data.count, limit: limit)
        }
        return data
    }

    /// Size of the file `url` points at, in bytes.
    ///
    /// `stat`, not `FileManager.attributesOfItem`: the latter is `lstat`, so
    /// for a symlink it reports the link's own few bytes and every size limit
    /// passes — then the read loads the target, however large it is.
    public static func fileSize(of url: URL) throws -> Int {
        var info = stat()
        let result = url.withUnsafeFileSystemRepresentation { path in
            path.map { stat($0, &info) } ?? -1
        }
        guard result == 0 else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: url.path])
        }
        return Int(info.st_size)
    }

    /// Reads at most the first `count` bytes of a file.
    public static func head(of url: URL, count: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return (try handle.read(upToCount: count)) ?? Data()
    }

    /// Reads the trailing `count` bytes of a file without loading the whole thing.
    ///
    /// Needed by the log renderer: for a multi-gigabyte log the interesting part is
    /// the end, and by the SAUCE parser, which lives in the last 128 bytes.
    public static func tail(of url: URL, count: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        let start = end > UInt64(count) ? end - UInt64(count) : 0
        try handle.seek(toOffset: start)
        // Bounded: a log still being written keeps growing past `end`.
        return try handle.read(upToCount: count) ?? Data()
    }

    // MARK: Window edges

    /// Cuts a head read back to the last complete line.
    ///
    /// Must run on the bytes, **before** decoding. A window boundary that lands
    /// inside a multi-byte UTF-8 sequence makes the UTF-8 decode fail outright,
    /// and `decode` then falls through to the legacy codepage — turning every
    /// accented character in the file into mojibake, not just the split one.
    ///
    /// With no newline in the window at all (a minified bundle, say) only the
    /// partial trailing sequence is dropped.
    public static func droppingRaggedLastLine(_ data: Data) -> Data {
        if let bom = unicodeBOM(data), bom.encoding != .utf8 {
            return droppingRaggedLastLineUTF16(data, bomLength: bom.length,
                                               littleEndian: bom.encoding == .utf16LittleEndian)
        }
        if let newline = data.lastIndex(of: 0x0A) {
            return data.prefix(upTo: newline)
        }
        var end = data.endIndex
        var continuation = 0
        while continuation < 3, end > data.startIndex, data[end - 1] & 0xC0 == 0x80 {
            end -= 1
            continuation += 1
        }
        guard end > data.startIndex else { return data }
        let lead = data[end - 1]
        let expected = lead >= 0xF0 ? 4 : lead >= 0xE0 ? 3 : lead >= 0xC0 ? 2 : 1
        return expected > continuation + 1 ? data.prefix(upTo: end - 1) : data
    }

    /// Cuts a tail read forward to the first complete line. See
    /// `droppingRaggedLastLine` for why this happens on bytes.
    ///
    /// UTF-16 is not handled: a tail has no BOM to recognise it by, and its
    /// NULs fail the binary sniff anyway.
    public static func droppingRaggedFirstLine(_ data: Data) -> Data {
        if let newline = data.firstIndex(of: 0x0A) {
            return data.suffix(from: newline + 1)
        }
        var start = data.startIndex
        var dropped = 0
        while dropped < 3, start < data.endIndex, data[start] & 0xC0 == 0x80 {
            start += 1
            dropped += 1
        }
        return data.suffix(from: start)
    }

    /// UTF-16 code units are two bytes, so the cut must stay on an even offset
    /// and a newline is `0A 00` (LE) or `00 0A` (BE) at one.
    private static func droppingRaggedLastLineUTF16(_ data: Data, bomLength: Int,
                                                    littleEndian: Bool) -> Data {
        var length = data.count - data.count % 2
        while length > bomLength + 2 {
            let a = data[data.startIndex + length - 2]
            let b = data[data.startIndex + length - 1]
            let isNewline = littleEndian ? (a == 0x0A && b == 0) : (a == 0 && b == 0x0A)
            if isNewline { return data.prefix(length - 2) }
            length -= 2
        }
        return data.prefix(length)
    }

    /// Decodes `data` as text, preferring UTF-8 and falling back to `legacy`.
    ///
    /// The heuristic: if any byte has the high bit set **and** the whole buffer is
    /// valid UTF-8, the author meant UTF-8 — CP437 art almost never forms valid
    /// UTF-8 sequences by accident. Pure ASCII decodes identically either way, so
    /// there is nothing to decide.
    public static func decode(
        _ data: Data,
        legacy: String.Encoding = cp437
    ) throws -> (text: String, encoding: String.Encoding) {
        if let bom = decodeUnicodeBOM(data) { return bom }

        let hasHighBytes = data.contains { $0 >= 0x80 }
        if !hasHighBytes {
            guard let ascii = String(data: data, encoding: .utf8) else {
                throw QLAllError.notText
            }
            return (ascii, .utf8)
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return (utf8, .utf8)
        }
        // Not UTF-8. A single-byte codepage "decodes" any bytes at all, so
        // trying the group's legacy codepage next would never fail — and a
        // Shift-JIS subtitle or a KOI8-R readme would come out as mojibake
        // every time. Let Foundation's detector weigh the real candidates
        // first; the group's codepage is still the tie-breaker it prefers.
        if legacy != cp437, let guess = detect(data, preferring: legacy) {
            return guess
        }
        if let text = String(data: data, encoding: legacy) {
            return (text, legacy)
        }
        if let text = String(data: data, encoding: .windowsCP1252) {
            return (text, .windowsCP1252)
        }
        throw QLAllError.notText
    }

    /// Foundation's encoding detector over the codepages text files in the
    /// wild actually use, in the order they should win ties. CP437 art is
    /// excluded on purpose: box-drawing bytes look like every East Asian
    /// encoding to a statistical detector.
    private static func detect(_ data: Data,
                               preferring legacy: String.Encoding) -> (String, String.Encoding)? {
        var candidates: [String.Encoding] = [
            legacy, .windowsCP1252, .isoLatin1, .isoLatin2, .windowsCP1250,
            .shiftJIS, .japaneseEUC, .iso2022JP,
            .windowsCP1251, .macOSRoman
        ]
        for extra in [cfEncoding(.GB_18030_2000), cfEncoding(.big5), cfEncoding(.EUC_KR), cfEncoding(.KOI8_R)] {
            candidates.append(extra)
        }
        var seen = Set<UInt>()
        candidates = candidates.filter { seen.insert($0.rawValue).inserted }

        var converted: NSString?
        var lossy: ObjCBool = false
        let raw = NSString.stringEncoding(
            for: data,
            encodingOptions: [
                .suggestedEncodingsKey: candidates.map { NSNumber(value: $0.rawValue) },
                .useOnlySuggestedEncodingsKey: true,
                .allowLossyKey: false
            ],
            convertedString: &converted,
            usedLossyConversion: &lossy
        )
        guard raw != 0, !lossy.boolValue, let text = converted else { return nil }
        return (text as String, String.Encoding(rawValue: raw))
    }

    private static func cfEncoding(_ encoding: CFStringEncodings) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue)))
    }

    /// Honours a UTF-8 / UTF-16 byte order mark if present.
    ///
    /// The mark is dropped before decoding in every case. The explicit-endian
    /// UTF-16 encodings do *not* consume it themselves — they hand back a
    /// leading U+FEFF, an invisible character that then sits in front of the
    /// first line and defeats any start-of-line rule (`#include`, `<?xml`).
    private static func decodeUnicodeBOM(_ data: Data) -> (String, String.Encoding)? {
        guard let bom = unicodeBOM(data) else { return nil }
        guard let text = String(data: data.dropFirst(bom.length), encoding: bom.encoding) else {
            return nil
        }
        return (text, bom.encoding)
    }

    /// The byte order mark at the start of `data`, if any.
    static func unicodeBOM(_ data: Data) -> (encoding: String.Encoding, length: Int)? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return (.utf8, 3) }
        if data.starts(with: [0xFF, 0xFE]) { return (.utf16LittleEndian, 2) }
        if data.starts(with: [0xFE, 0xFF]) { return (.utf16BigEndian, 2) }
        return nil
    }

    /// Splits into lines, normalising CRLF and lone CR.
    ///
    /// DOS line endings are the norm for the legacy formats in scope, and a stray
    /// `\r` left in the string renders as a visible glyph or eats the line.
    public static func lines(_ text: String) -> [String] {
        // Swift treats "\r\n" as one Character, so a single pass suffices.
        text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }
            .map(String.init)
    }

    /// Drops trailing blank lines, which most authoring tools leave behind.
    public static func trimmingTrailingBlankLines(_ lines: [String]) -> [String] {
        guard let last = lines.lastIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
        else { return [] }
        return Array(lines[...last])
    }
}
