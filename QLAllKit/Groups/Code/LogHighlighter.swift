//
//  LogHighlighter.swift
//  QLAllKit
//
//  Log files are not a language, so the LanguageSpec tokeniser is the wrong
//  tool: there are no keywords, no nesting, and the interesting structure is
//  positional. A log line is a timestamp, then a level, then a logger name,
//  then free text — and what a reader actually wants at a glance is "where are
//  the errors". So this is a line-oriented pattern matcher instead.
//
//  Deliberately regex-driven despite the cost. A log can be tens of thousands
//  of lines, but the preview only ever renders a window of them (see
//  CodeDocument's tail read), so the total work stays bounded, and NSRegular-
//  Expression on a few hundred short lines is well under a millisecond.
//

import Foundation

public enum LogHighlighter {

    /// Severity, which is the one thing worth colouring differently per value.
    public enum Level: Sendable {
        case fatal, error, warning, info, debug, trace
    }

    /// A highlighted span plus, for level tokens, which level it was.
    public struct Span: Sendable {
        public let location: Int
        public let length: Int
        public let kind: TokenKind
        public let level: Level?
    }

    /// Highlights `text` and reports the severity of each line, so the renderer
    /// can tint whole rows as well as individual runs.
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

        // Later rules are lower priority: sort by start, then drop anything
        // that overlaps a span already taken. Without this a URL inside a
        // quoted string would be painted twice with conflicting colours.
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

        // Single-letter levels. Only ever reached from the anchored rules below,
        // never from a bare word match — a lone `E` in prose is not an error.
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

        // Exactly two visual elements survive on purpose: the timestamp (so the
        // eye can walk the time axis) and the severity (so it can find trouble).
        // Everything else — quoted strings, URLs, UUIDs, numbers, logger names —
        // was noise that made every line a christmas tree.
        return [
            // Timestamps. ISO-8601 first (most specific), then syslog's
            // "Jul 27 03:14:15", then a bare bracketed or leading clock time,
            // then a unix epoch in seconds or milliseconds.
            rule(#"\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(?:[.,]\d{1,9})?(?:Z|[+-]\d{2}:?\d{2})?"#, .comment),
            rule(#"(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\s+\d{1,2}\s+\d{2}:\d{2}:\d{2}"#, .comment),
            // Android/logcat: `07-27 03:14:15.123`, a month-day with no year.
            rule(#"\b\d{2}-\d{2}\s\d{2}:\d{2}:\d{2}(?:[.,]\d{1,9})?"#, .comment),
            rule(#"\d{2}:\d{2}:\d{2}(?:[.,]\d{1,9})?"#, .comment),
            rule(#"\b1\d{9}(?:\d{3})?(?:\.\d{1,9})?\b"#, .comment),

            // Single-letter levels, only where the format pins them down.
            //
            // logcat: `07-27 03:14:15.123  1234  5678 E ActivityManager: ...`
            // — pid and tid, then the letter, then a tag and a colon.
            rule(#"\s\d+\s+\d+\s+([VDIWEF])\s+[^\s:]+:"#, .keyword),
            // TeamCity: `[03:14:15]W: message` — the letter sits between the
            // closing bracket of the clock and the colon. The bracket must
            // close on its own line: `[^\]]+` alone runs on through the
            // file looking for one, once for every line that opens with `[`.
            rule(#"^\[[^\]\r\n]+\]([IWEVD])[ \t]*:"#, .keyword, [.anchorsMatchLines]),

            // Severity words, as whole words so a level is caught wherever it
            // stands alone — `[error]`, `ERROR`, `error:`, `, Info,`.
            //
            // Case-insensitive on purpose. Uppercase is only one of the three
            // conventions in the wild: Java and Python emit `INFO`, Go's slog and
            // .NET emit `Info`, and Docker, systemd and most JSON loggers emit
            // `info`. Matching one of the three left the other two grey.
            // `INFORMATION` and `SUCCESS` are here for Azure and Loguru; both
            // are listed before the shorter alternatives they contain so the
            // longer word wins.
            rule(#"\b(FATAL|CRITICAL|CRIT|PANIC|EMERG|ALERT|SEVERE|EXCEPTION|ERROR|ERR|WARNING|WARN|NOTICE|INFORMATION|INFO|SUCCESS|DEBUG|TRACE|VERBOSE|FINEST|FINER|FINE)\b"#,
                 .keyword, [.caseInsensitive])
        ].compactMap { $0 }
    }()
}
