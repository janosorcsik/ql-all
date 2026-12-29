import AppKit
import Foundation

/// Shared formatting so every panel matches Finder's `12,345 files`, `4.2 MB`.
public enum Human {

    // MARK: Numbers

    public static func integer(_ value: Int) -> String {
        value.formatted(.number.grouping(.automatic))
    }

    /// `1 file`, `12,345 files`. Pass `plural` when adding an "s" is wrong.
    public static func count(_ value: Int, _ noun: String, plural: String? = nil) -> String {
        let word = value == 1 ? noun : (plural ?? noun + "s")
        return "\(integer(value)) \(word)"
    }

    /// `—` for zero.
    public static func bytes(_ value: some BinaryInteger) -> String {
        guard value > 0 else { return "—" }
        return Int64(clamping: value)
            .formatted(.byteCount(style: .file, allowedUnits: [.bytes, .kb, .mb, .gb, .tb]))
    }

    public static func date(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    /// `1:47:22`, or `4:31` under an hour: the QuickTime convention.
    public static func timecode(_ seconds: Double) -> String {
        guard let seconds = seconds.plausibleSeconds else { return "--:--" }
        let total = Int(seconds.rounded())
        let (hours, minutes, secs) = (total / 3600, total / 60 % 60, total % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs)
                         : String(format: "%d:%02d", minutes, secs)
    }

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

    public static func fields(_ parts: [String]) -> String {
        parts.filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }

    // MARK: Type

    /// Text styles rather than literal sizes, so panels track system settings.
    @MainActor
    public static func font(_ style: NSFont.TextStyle, weight: NSFont.Weight = .regular) -> NSFont {
        let base = NSFont.preferredFont(forTextStyle: style)
        return weight == .regular ? base : .systemFont(ofSize: base.pointSize, weight: weight)
    }

    /// For number columns that must line up without looking like code.
    @MainActor
    public static func digits(_ style: NSFont.TextStyle, weight: NSFont.Weight = .regular) -> NSFont {
        .monospacedDigitSystemFont(ofSize: NSFont.preferredFont(forTextStyle: style).pointSize,
                                   weight: weight)
    }

    @MainActor
    public static func mono(_ style: NSFont.TextStyle, weight: NSFont.Weight = .regular) -> NSFont {
        .monospacedSystemFont(ofSize: NSFont.preferredFont(forTextStyle: style).pointSize,
                              weight: weight)
    }
}
