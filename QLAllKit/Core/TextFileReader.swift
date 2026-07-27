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

    /// Reads `url`, refusing files above `limit` bytes.
    ///
    /// Uses `mappedIfSafe` so large files cost virtual address space rather than
    /// resident memory; the extension's footprint stays small.
    public static func data(at url: URL, limit: Int) throws -> Data {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? Int) ?? 0
        guard size <= limit else {
            throw QLAllError.fileTooLarge(actual: size, limit: limit)
        }
        guard size > 0 else { throw QLAllError.empty }
        return try Data(contentsOf: url, options: [.mappedIfSafe])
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
        return try handle.readToEnd() ?? Data()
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
        if let text = String(data: data, encoding: legacy) {
            return (text, legacy)
        }
        if let text = String(data: data, encoding: .windowsCP1252) {
            return (text, .windowsCP1252)
        }
        throw QLAllError.notText
    }

    /// Honours a UTF-8 / UTF-16 byte order mark if present.
    private static func decodeUnicodeBOM(_ data: Data) -> (String, String.Encoding)? {
        let bytes = [UInt8](data.prefix(3))
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF,
           let text = String(data: data.dropFirst(3), encoding: .utf8) {
            return (text, .utf8)
        }
        if bytes.count >= 2, bytes[0] == 0xFF, bytes[1] == 0xFE,
           let text = String(data: data, encoding: .utf16LittleEndian) {
            return (text, .utf16LittleEndian)
        }
        if bytes.count >= 2, bytes[0] == 0xFE, bytes[1] == 0xFF,
           let text = String(data: data, encoding: .utf16BigEndian) {
            return (text, .utf16BigEndian)
        }
        return nil
    }

    /// Splits into lines, normalising CRLF and lone CR.
    ///
    /// DOS line endings are the norm for the legacy formats in scope, and a stray
    /// `\r` left in the string renders as a visible glyph or eats the line.
    public static func lines(_ text: String) -> [String] {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
    }

    /// Drops trailing blank lines, which most authoring tools leave behind.
    public static func trimmingTrailingBlankLines(_ lines: [String]) -> [String] {
        var result = lines
        while let last = result.last,
              last.trimmingCharacters(in: .whitespaces).isEmpty {
            result.removeLast()
        }
        return result
    }
}
