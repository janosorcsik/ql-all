import AppKit
import Foundation

/// Formatting for text a person reads: grouped digits, correct plurals, file
/// sizes, and type sizes that follow the system rather than literal points.
///
/// Every header line in the suite goes through here, so the panels agree with
/// each other and with Finder about how `12,345 files` or `4.2 MB` look.
public enum Human {

    // MARK: Numbers

    /// `12,345` in the user's locale.
    public static func integer(_ value: Int) -> String {
        value.formatted(.number.grouping(.automatic))
    }

    /// `1 file`, `12,345 files`. Pass `plural` when adding an "s" is wrong.
    public static func count(_ value: Int, _ noun: String, plural: String? = nil) -> String {
        let word = value == 1 ? noun : (plural ?? noun + "s")
        return "\(integer(value)) \(word)"
    }

    /// `4.2 MB`, the way Finder states it. Documents are parsed off the main
    /// actor, so no shared formatter: `ByteCountFormatter` is not `Sendable`.
    public static func bytes(_ value: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB]
        return formatter.string(fromByteCount: value)
    }

    public static func bytes(_ value: Int) -> String { bytes(Int64(value)) }

    /// `UTF-8`, `Windows-1252`, `Japanese (Shift JIS)` — the short form for
    /// the Unicode encodings everybody knows, the system's own name for the
    /// rest.
    public static func encodingName(_ encoding: String.Encoding) -> String {
        switch encoding {
        case .utf8: return "UTF-8"
        case .utf16, .utf16LittleEndian, .utf16BigEndian: return "UTF-16"
        case .windowsCP1252: return "Windows-1252"
        case .windowsCP1250: return "Windows-1250"
        case .windowsCP1251: return "Windows-1251"
        case .isoLatin1: return "Latin-1"
        case .isoLatin2: return "Latin-2"
        case .ascii: return "ASCII"
        case TextFileReader.cp437: return "CP437"
        default: return String.localizedName(of: encoding)
        }
    }

    /// Joins header fields with the suite's separator.
    public static func fields(_ parts: [String]) -> String {
        parts.filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }

    // MARK: Type

    /// System text style at the system's size, with an optional weight. Using
    /// the text styles rather than literal point sizes is most of what makes a
    /// panel read as native: the sizes track the user's settings and match
    /// Finder's own hierarchy.
    @MainActor
    public static func font(_ style: NSFont.TextStyle, weight: NSFont.Weight = .regular) -> NSFont {
        let base = NSFont.preferredFont(forTextStyle: style)
        return weight == .regular ? base : .systemFont(ofSize: base.pointSize, weight: weight)
    }

    /// Monospaced digits at a text style's size, for columns of numbers,
    /// sizes and timecodes that must line up without looking like code.
    @MainActor
    public static func digits(_ style: NSFont.TextStyle, weight: NSFont.Weight = .regular) -> NSFont {
        .monospacedDigitSystemFont(ofSize: NSFont.preferredFont(forTextStyle: style).pointSize,
                                   weight: weight)
    }

    /// Monospaced at a text style's size, for hashes, paths and code.
    @MainActor
    public static func mono(_ style: NSFont.TextStyle, weight: NSFont.Weight = .regular) -> NSFont {
        .monospacedSystemFont(ofSize: NSFont.preferredFont(forTextStyle: style).pointSize,
                              weight: weight)
    }
}
