import Foundation
import OSLog

/// `log stream --predicate 'subsystem == "dev.local.qlall"'`
public enum QLAllLog {
    public static let subsystem = "dev.local.qlall"

    public static func preview(_ group: PreviewGroup) -> Logger {
        Logger(subsystem: subsystem, category: "\(group.rawValue).preview")
    }

    public static func thumbnail(_ group: PreviewGroup) -> Logger {
        Logger(subsystem: subsystem, category: "\(group.rawValue).thumbnail")
    }

    /// Per-phase timing for Instruments.
    public static func signposter(_ group: PreviewGroup) -> OSSignposter {
        OSSignposter(subsystem: subsystem, category: "\(group.rawValue).preview")
    }
}

/// Also control flow: throwing makes Quick Look move on to the next generator,
/// which is how the catch-all Code group declines binaries.
public enum QLAllError: LocalizedError, Sendable {
    case fileTooLarge(actual: Int, limit: Int)
    case notText
    case empty
    case unsupported(String)
    case malformed(String)
    /// Password or DRM; the value names the scheme when known.
    case protected(String?)

    /// `PreviewProblem`'s wording with the neutral noun "file".
    public var errorDescription: String? {
        let problem = PreviewProblem(group: .code, error: self)
        return "\(problem.title). \(problem.detail)"
    }

    /// Strips library prefixes and trailing full stops from parser messages.
    static func tidy(_ reason: String) -> String {
        var text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["libarchive: ", "SwiftSubtitles: ", "EPUB: "] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        while text.hasSuffix(".") { text.removeLast() }
        return text.isEmpty ? "unreadable" : text
    }
}
