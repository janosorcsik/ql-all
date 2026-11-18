import Foundation
import OSLog

/// Logging for every ql-all extension.
///
/// Everything goes under the `dev.local.qlall` subsystem so a single predicate
/// catches the whole suite:
///
///     log stream --predicate 'subsystem == "dev.local.qlall"'
///
/// This matters more than usual here: Quick Look extensions run as sandboxed
/// XPC services, so there is no console, no debugger by default, and a thrown
/// error is silently swallowed by the system (it just falls back to the next
/// generator). The log is the only window into what happened.
public enum QLAllLog {
    public static let subsystem = "dev.local.qlall"

    public static func preview(_ group: PreviewGroup) -> Logger {
        Logger(subsystem: subsystem, category: "\(group.rawValue).preview")
    }

    public static func thumbnail(_ group: PreviewGroup) -> Logger {
        Logger(subsystem: subsystem, category: "\(group.rawValue).thumbnail")
    }

    /// Signposts for the phases inside one preview, so Instruments (or
    /// `log stream --signpost`) can show where the time went rather than
    /// the single "rendered in N ms" total the host controller logs.
    public static func signposter(_ group: PreviewGroup) -> OSSignposter {
        OSSignposter(subsystem: subsystem, category: "\(group.rawValue).preview")
    }
}

/// Errors raised by the ql-all renderers.
///
/// Throwing out of `preparePreviewOfFile(at:)` tells Quick Look "I cannot handle
/// this", which makes it move on to the next candidate generator. That is the
/// desired behaviour for the catch-all Code group when it meets a binary file,
/// so these errors are a control-flow mechanism, not just diagnostics.
public enum QLAllError: LocalizedError, Sendable {
    /// The file is larger than the group's budget.
    case fileTooLarge(actual: Int, limit: Int)
    /// The bytes are not text in any encoding we tried.
    case notText
    /// The file parsed but contained nothing renderable.
    case empty
    /// The format is understood but this build cannot render it.
    case unsupported(String)
    /// Parsing failed.
    case malformed(String)
    /// The content is locked by a password or by rights management. The
    /// value names the scheme when the file says which one it is.
    case protected(String?)

    /// A plain sentence for logs and for callers that have nothing better.
    /// The panel words its own message (see `PreviewProblem`).
    public var errorDescription: String? {
        switch self {
        case let .fileTooLarge(actual, limit):
            return "This file is \(Human.bytes(actual)); previews stop at \(Human.bytes(limit))."
        case .notText:
            return "This doesn't look like a text file."
        case .empty:
            return "There's nothing in this file to show."
        case let .unsupported(what):
            return "This kind of file isn't supported yet (\(what))."
        case let .malformed(why):
            return "The file seems to be damaged (\(Self.tidy(why)))."
        case let .protected(scheme?):
            return "This file is protected by \(scheme)."
        case .protected(nil):
            return "This file is protected and can't be read without its key."
        }
    }

    /// Parser messages arrive with a library prefix and their own full stop;
    /// neither belongs inside our sentence.
    static func tidy(_ reason: String) -> String {
        var text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["libarchive: ", "SwiftSubtitles: ", "EPUB: "] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        while text.hasSuffix(".") { text.removeLast() }
        return text.isEmpty ? "unreadable" : text
    }
}
