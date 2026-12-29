import Foundation
import OSLog

/// Logging for every extension, under one subsystem:
///
///     log stream --predicate 'subsystem == "dev.local.qlall"'
///
/// Extensions are sandboxed XPC services; the log is the only window in.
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

    /// The panel's own wording (see `PreviewProblem`) with the neutral noun
    /// "file", for logs and callers that don't know the group.
    public var errorDescription: String? {
        let problem = PreviewProblem(group: .code, error: self)
        return "\(problem.title). \(problem.detail)"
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
