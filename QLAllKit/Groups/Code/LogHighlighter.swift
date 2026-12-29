// Regex-driven and line-oriented; affordable because CodeDocument only ever
// hands over a bounded window of the log.

import Foundation

public enum LogHighlighter {

    public enum Level: Sendable {
        case fatal, error, warning, info, debug, trace
    }

    public struct Span: Sendable {
        public let location: Int
        public let length: Int
        public let kind: TokenKind
        /// Set for level tokens only.
        public let level: Level?
    }

    public static func highlight(_ text: String) -> [Span] {
        let full = NSRange(location: 0, length: (text as NSString).length)
        var spans: [Span] = []
        spans.reserveCapacity(full.length / 40)

        for rule in rules {
            rule.regex.enumerateMatches(in: text, options: [], range: full) { match, _, _ in
                guard let match else { return }
                let range = match.numberOfRanges > 1 ? match.range(at: 1) : match.range
                guard range.location != NSNotFound, range.length > 0 else { return }

                var level: Level?
                if rule.kind == .keyword {
                    let word = (text as NSString).substring(with: range).uppercased()
                    level = Self.level(for: word)
                }
                spans.append(Span(location: range.location, length: range.length,
                                  kind: rule.kind, level: level))
            }
        }

        // Drop spans overlapping one already taken.
        spans.sort { lhs, rhs in
            lhs.location == rhs.location ? lhs.length > rhs.length : lhs.location < rhs.location
        }
        var result: [Span] = []
        var consumed = 0
        for span in spans where span.location >= consumed {
            result.append(span)
            consumed = span.location + span.length
        }
        return result
    }

    private static func level(for word: String) -> Level? {
        switch word {
        case "FATAL", "CRITICAL", "CRIT", "PANIC", "EMERG", "ALERT", "SEVERE":
            return .fatal
        case "ERROR", "ERR", "FAIL", "FAILED", "FAILURE", "EXCEPTION":
            return .error
        case "WARN", "WARNING", "NOTICE":
            return .warning
        case "INFO", "INFORMATION", "NOTE", "SUCCESS":
            return .info
        case "DEBUG", "FINE", "FINER":
            return .debug
        case "TRACE", "VERBOSE", "FINEST":
            return .trace

        // Only reached from the anchored rules below, never a bare word match.
        case "F": return .fatal
        case "E": return .error
        case "W": return .warning
        case "I": return .info
        case "D": return .debug
        case "V": return .trace

        default:
            return nil
        }
    }

    // MARK: Patterns

    private struct Rule {
        let regex: NSRegularExpression
        let kind: TokenKind
    }

    /// Order matters: earlier rules win overlaps.
    private static let rules: [Rule] = {
        func rule(_ pattern: String, _ kind: TokenKind,
                  _ options: NSRegularExpression.Options = []) -> Rule? {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
                return nil
            }
            return Rule(regex: regex, kind: kind)
        }

        // Only timestamps and severities are coloured, on purpose.
        return [
            // Timestamps: ISO-8601, syslog, logcat, bare clock, unix epoch (s/ms).
            rule(#"\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(?:[.,]\d{1,9})?(?:Z|[+-]\d{2}:?\d{2})?"#, .comment),
            rule(#"(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\s+\d{1,2}\s+\d{2}:\d{2}:\d{2}"#, .comment),
            rule(#"\b\d{2}-\d{2}\s\d{2}:\d{2}:\d{2}(?:[.,]\d{1,9})?"#, .comment),
            rule(#"\d{2}:\d{2}:\d{2}(?:[.,]\d{1,9})?"#, .comment),
            rule(#"\b1\d{9}(?:\d{3})?(?:\.\d{1,9})?\b"#, .comment),

            // logcat: `07-27 03:14:15.123  1234  5678 E Tag: ...` (pid, tid, letter).
            rule(#"\s\d+\s+\d+\s+([VDIWEF])\s+[^\s:]+:"#, .keyword),
            // TeamCity: `[03:14:15]W: message`. The bracket must close on the
            // same line, or `[^\]]+` scans the rest of the file per `[` line.
            rule(#"^\[[^\]\r\n]+\]([IWEVD])[ \t]*:"#, .keyword, [.anchorsMatchLines]),

            // Case-insensitive: loggers emit `INFO`, `Info` and `info` alike.
            // Longer alternatives come first so they win.
            rule(#"\b(FATAL|CRITICAL|CRIT|PANIC|EMERG|ALERT|SEVERE|EXCEPTION|ERROR|ERR|WARNING|WARN|NOTICE|INFORMATION|INFO|SUCCESS|DEBUG|TRACE|VERBOSE|FINEST|FINER|FINE)\b"#,
                 .keyword, [.caseInsensitive])
        ].compactMap { $0 }
    }()
}
