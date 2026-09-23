//
//  SyntaxHighlighter.swift
//  QLAllKit
//
//  The generic tokeniser. One pass over the source, driven entirely by a
//  LanguageSpec, producing a flat list of (range, kind) spans.
//
//  It walks UTF-16 offsets rather than String.Index because the output feeds
//  straight into NSAttributedString, which is UTF-16 addressed. Converting
//  between the two for every token on a ten thousand line file is measurably
//  slower than just staying in UTF-16 the whole way.
//

import Foundation

/// One highlighted span. Offsets are UTF-16, matching NSAttributedString.
public struct Token: Sendable {
    public let location: Int
    public let length: Int
    public let kind: TokenKind
}

public enum SyntaxHighlighter {

    /// Tokenises `text` according to `spec`.
    ///
    /// Non-highlighted runs are simply absent from the result; the renderer
    /// paints the whole string in the default colour first and then overlays
    /// these spans, which is both simpler and faster than emitting a `.plain`
    /// token for every gap.
    public static func tokenize(_ text: String, spec: LanguageSpec) -> [Token] {
        let scalars = Array(text.utf16)
        var tokens: [Token] = []
        tokens.reserveCapacity(scalars.count / 8)

        var i = 0
        var atLineStart = true
        let count = scalars.count

        while i < count {
            let c = scalars[i]

            // Whitespace: cheap fast path, and it maintains atLineStart.
            if c == 0x0A || c == 0x0D {
                atLineStart = true
                i += 1
                continue
            }
            if c == 0x20 || c == 0x09 {
                i += 1
                continue
            }

            // Preprocessor directives own the whole line.
            if atLineStart, !spec.preprocessorPrefixes.isEmpty {
                if spec.preprocessorPrefixes.contains(where: { matches($0, in: scalars, at: i) }) {
                    let end = endOfLine(scalars, from: i)
                    tokens.append(Token(location: i, length: end - i, kind: .preprocessor))
                    i = end
                    continue
                }
            }
            atLineStart = false

            // Block comments before line comments: Lua's `--[[` starts with
            // its `--` line marker, and checking the line marker first meant
            // a block comment was never recognised.
            if let rule = spec.blockComments.first(where: { matches($0.open, in: scalars, at: i) }) {
                let end = endOfBlockComment(scalars, from: i, rule: rule)
                tokens.append(Token(location: i, length: end - i, kind: .comment))
                i = end
                continue
            }

            // Line comments.
            if spec.lineComments.contains(where: { matches($0, in: scalars, at: i) }),
               !isHashNotComment(scalars, at: i, spec: spec) {
                let end = endOfLine(scalars, from: i)
                tokens.append(Token(location: i, length: end - i, kind: .comment))
                i = end
                continue
            }

            // String literals. Longest opener first so `"""` beats `"`.
            if let rule = bestStringRule(spec, in: scalars, at: i) {
                let end = endOfString(scalars, from: i, rule: rule)
                tokens.append(Token(location: i, length: end - i, kind: .string))
                i = end
                continue
            }

            // Sigil-prefixed specials: $1, :name, @var, #temp.
            if spec.specialPrefixUnits.contains(c) {
                var j = i + 1
                while j < count, isIdentifierBody(scalars[j], spec: spec) { j += 1 }
                if j > i + 1 {
                    tokens.append(Token(location: i, length: j - i, kind: .special))
                    i = j
                    continue
                }
            }

            // Numbers. A digit, or a dot immediately followed by a digit.
            if isDigit(c) || (c == 0x2E && i + 1 < count && isDigit(scalars[i + 1])) {
                let end = endOfNumber(scalars, from: i)
                tokens.append(Token(location: i, length: end - i, kind: .number))
                i = end
                continue
            }

            // Identifiers and keywords.
            if isIdentifierStart(c, spec: spec) {
                var j = i + 1
                while j < count, isIdentifierBody(scalars[j], spec: spec) { j += 1 }
                let word = String(decoding: scalars[i..<j], as: UTF16.self)
                let probe = spec.caseInsensitiveKeywords ? word.uppercased() : word

                if spec.keywords.contains(probe) {
                    tokens.append(Token(location: i, length: j - i, kind: .keyword))
                } else if spec.types.contains(probe) {
                    tokens.append(Token(location: i, length: j - i, kind: .type))
                } else if spec.literals.contains(probe) {
                    tokens.append(Token(location: i, length: j - i, kind: .number))
                }
                i = j
                continue
            }

            i += 1
        }

        return tokens
    }

    // MARK: Scanners

    /// A `#` that is a line-comment marker but, here, is not a comment:
    ///
    /// * shell and Perl `$#` and `${#name}` — length and last-index forms;
    /// * a language that also lists `#` as a sigil (SQL's `#temp` tables)
    ///   when an identifier follows directly.
    private static func isHashNotComment(_ scalars: [UInt16], at index: Int, spec: LanguageSpec) -> Bool {
        guard scalars[index] == 0x23 else { return false }
        if index > 0, scalars[index - 1] == 0x24 { return true }
        if index > 1, scalars[index - 1] == 0x7B, scalars[index - 2] == 0x24 { return true }
        if spec.specialPrefixUnits.contains(0x23), index + 1 < scalars.count,
           isIdentifierBody(scalars[index + 1], spec: spec) {
            return true
        }
        return false
    }

    /// Allocation-free prefix test. This runs for every non-blank character
    /// times every marker in the spec, so the old `Array(needle.utf16)` here
    /// was a heap allocation per character per marker — the single hottest
    /// thing in a 512 KB source view. `String.utf16` is a view over the
    /// string's storage (UTF-8 internally, transcoded on the fly, but with no
    /// allocation); comparing the first unit first rejects almost everything
    /// before touching the rest.
    private static func matches(_ needle: String, in scalars: [UInt16], at index: Int) -> Bool {
        let units = needle.utf16
        let length = units.count
        guard length > 0, index + length <= scalars.count,
              scalars[index] == units[units.startIndex] else { return false }
        var offset = 1
        var cursor = units.index(after: units.startIndex)
        while cursor != units.endIndex {
            if scalars[index + offset] != units[cursor] { return false }
            offset += 1
            cursor = units.index(after: cursor)
        }
        return true
    }

    private static func endOfLine(_ scalars: [UInt16], from index: Int) -> Int {
        var i = index
        while i < scalars.count, scalars[i] != 0x0A, scalars[i] != 0x0D { i += 1 }
        return i
    }

    private static func endOfBlockComment(
        _ scalars: [UInt16],
        from index: Int,
        rule: BlockCommentRule
    ) -> Int {
        let openLength = rule.open.utf16.count
        let closeLength = rule.close.utf16.count
        var depth = 1
        var i = index + openLength

        while i < scalars.count {
            if rule.nests, matches(rule.open, in: scalars, at: i) {
                depth += 1
                i += openLength
                continue
            }
            if matches(rule.close, in: scalars, at: i) {
                depth -= 1
                i += closeLength
                if depth == 0 { return i }
                continue
            }
            i += 1
        }
        // Unterminated: the comment runs to the end, which is what an editor
        // shows too, and it is a useful visual cue that the file is broken.
        return scalars.count
    }

    private static func bestStringRule(
        _ spec: LanguageSpec,
        in scalars: [UInt16],
        at index: Int
    ) -> StringRule? {
        var best: StringRule?
        for rule in spec.strings where matches(rule.open, in: scalars, at: index) {
            if best == nil || rule.open.utf16.count > best!.open.utf16.count {
                best = rule
            }
        }
        return best
    }

    private static func endOfString(_ scalars: [UInt16], from index: Int, rule: StringRule) -> Int {
        let openLength = rule.open.utf16.count
        let closeLength = rule.close.utf16.count
        var i = index + openLength

        while i < scalars.count {
            let c = scalars[i]

            if !rule.spansLines, c == 0x0A || c == 0x0D {
                // An unterminated single-line string stops at the newline
                // rather than tinting the remainder of the file.
                return i
            }
            if rule.allowsBackslashEscape, c == 0x5C {
                i += 2
                continue
            }
            if matches(rule.close, in: scalars, at: i) {
                if rule.allowsDoubledClose, matches(rule.close, in: scalars, at: i + closeLength) {
                    i += closeLength * 2
                    continue
                }
                return i + closeLength
            }
            i += 1
        }
        return scalars.count
    }

    private static func endOfNumber(_ scalars: [UInt16], from index: Int) -> Int {
        var i = index

        // Radix prefixes: 0x1F, 0b1010, 0o777.
        if scalars[i] == 0x30, i + 1 < scalars.count {
            let next = scalars[i + 1] | 0x20  // lowercase
            if next == 0x78 || next == 0x62 || next == 0x6F {
                i += 2
                while i < scalars.count, isHexDigit(scalars[i]) || scalars[i] == 0x5F { i += 1 }
                return consumeNumericSuffix(scalars, from: i)
            }
        }

        var seenDot = false
        var seenExponent = false
        while i < scalars.count {
            let c = scalars[i]
            if isDigit(c) || c == 0x5F {          // digit or _ group separator
                i += 1
            } else if c == 0x2E, !seenDot, !seenExponent {
                // A dot only continues the number if a digit follows, so that
                // `1.max()` highlights `1` and not `1.`.
                guard i + 1 < scalars.count, isDigit(scalars[i + 1]) else { break }
                seenDot = true
                i += 1
            } else if (c | 0x20) == 0x65, !seenExponent {   // e / E
                let peek = i + 1 < scalars.count ? scalars[i + 1] : 0
                let signed = peek == 0x2B || peek == 0x2D
                let digitIndex = signed ? i + 2 : i + 1
                guard digitIndex < scalars.count, isDigit(scalars[digitIndex]) else { break }
                seenExponent = true
                i = digitIndex
            } else {
                break
            }
        }
        return consumeNumericSuffix(scalars, from: i)
    }

    /// Trailing type suffixes: `10UL`, `1.5f`, `100n`, `3px` is not a number
    /// but `3` followed by an identifier, so only a short run is taken.
    private static func consumeNumericSuffix(_ scalars: [UInt16], from index: Int) -> Int {
        var i = index
        var taken = 0
        while i < scalars.count, taken < 3, isLetter(scalars[i]) {
            i += 1
            taken += 1
        }
        return i
    }

    // MARK: Character classes

    private static func isDigit(_ c: UInt16) -> Bool { c >= 0x30 && c <= 0x39 }

    private static func isHexDigit(_ c: UInt16) -> Bool {
        if isDigit(c) { return true }
        let lower = c | 0x20
        return lower >= 0x61 && lower <= 0x66
    }

    private static func isLetter(_ c: UInt16) -> Bool {
        let lower = c | 0x20
        return lower >= 0x61 && lower <= 0x7A
    }

    private static func isIdentifierStart(_ c: UInt16, spec: LanguageSpec) -> Bool {
        if isLetter(c) { return true }
        // Anything above ASCII is treated as a letter: accented identifiers,
        // CJK, emoji in Swift identifiers. Cheaper and more permissive than a
        // real Unicode property lookup, and the failure mode is benign.
        if c >= 0x80 { return true }
        return spec.identifierExtraUnits.contains(c)
    }

    private static func isIdentifierBody(_ c: UInt16, spec: LanguageSpec) -> Bool {
        isDigit(c) || isIdentifierStart(c, spec: spec)
    }
}
