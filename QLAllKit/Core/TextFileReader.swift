import Foundation

/// Size-limited reads (Quick Look kills slow extensions) and legacy-encoding
/// decoding (CP437 NFOs, CP1252 subtitles).
public enum TextFileReader {

    /// IBM PC OEM codepage of ASCII/ANSI art: 0xB0–0xDF are shading and
    /// box-drawing glyphs.
    public static let cp437 = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue)
        )
    )

    /// Smaller files are read rather than mapped: a mapping can SIGBUS
    /// (uncatchable) if another process truncates the file mid-parse.
    static let mappingThreshold = 16 * 1024 * 1024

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

    /// `stat`, not `FileManager.attributesOfItem` (`lstat`), which reports a
    /// symlink's own size and would let any target past the limits.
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

    public static func head(of url: URL, count: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return (try handle.read(upToCount: count)) ?? Data()
    }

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

    /// Cuts a head read back to the last complete line, on bytes before
    /// decoding: a split UTF-8 sequence would fail the whole UTF-8 decode and
    /// fall back to the legacy codepage. Without a newline only the partial
    /// trailing sequence goes.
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

    /// Tail-read counterpart. No UTF-16: a tail has no BOM, and its NULs fail
    /// the binary sniff anyway.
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

    /// Cut stays on an even offset; newline is `0A 00` (LE) or `00 0A` (BE).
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

    /// Valid UTF-8 wins (CP437 art almost never forms it by accident), then
    /// `legacy`.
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
        // A single-byte codepage never fails to decode, so let Foundation's
        // detector try first or Shift-JIS/KOI8-R would always be mojibake.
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

    /// Candidates in tie-break order. CP437 is excluded: box-drawing bytes
    /// look like East Asian encodings to a statistical detector.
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

    /// The BOM is dropped first: explicit-endian UTF-16 decoding keeps a
    /// leading U+FEFF, which defeats start-of-line rules (`#include`, `<?xml`).
    private static func decodeUnicodeBOM(_ data: Data) -> (String, String.Encoding)? {
        guard let bom = unicodeBOM(data) else { return nil }
        guard let text = String(data: data.dropFirst(bom.length), encoding: bom.encoding) else {
            return nil
        }
        return (text, bom.encoding)
    }

    static func unicodeBOM(_ data: Data) -> (encoding: String.Encoding, length: Int)? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return (.utf8, 3) }
        if data.starts(with: [0xFF, 0xFE]) { return (.utf16LittleEndian, 2) }
        if data.starts(with: [0xFE, 0xFF]) { return (.utf16BigEndian, 2) }
        return nil
    }

    /// Splits on LF, CRLF and lone CR (`"\r\n"` is one Swift `Character`).
    public static func lines(_ text: String) -> [String] {
        text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }
            .map(String.init)
    }

    public static func trimmingTrailingBlankLines(_ lines: [String]) -> [String] {
        guard let last = lines.lastIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
        else { return [] }
        return Array(lines[...last])
    }
}
