//
//  LanguageSpec.swift
//  QLAllKit
//
//  A declarative description of one programming language, consumed by the
//  generic tokeniser in SyntaxHighlighter.swift.
//
//  Why not tree-sitter, or highlight.js in a JavaScript engine? Because a
//  Quick Look preview extension has to start, parse and draw inside a very
//  small time budget, in a sandbox, with no network. Tree-sitter would mean one
//  SPM dependency per language (about thirty of them) plus grammar files;
//  highlight.js would mean shipping a JavaScript runtime. Both are enormous
//  next to what this actually needs, which is: keywords in one colour, strings
//  in another, comments in a third, numbers in a fourth. A rule-driven lexer
//  does that in a few hundred lines with no dependencies and no cold start.
//
//  The trade-off is honest: this is lexical, not semantic. It does not know
//  that `count` is a variable and `Count` is a type, and it will not highlight
//  a language embedded in another (SQL inside a Swift string stays a string).
//  For glancing at a file with the space bar that is entirely sufficient.
//

import Foundation

/// One token class. The renderer maps these onto colours.
public enum TokenKind: Sendable {
    case plain
    case keyword
    case type
    case string
    case number
    case comment
    case preprocessor
    case punctuation
    case identifier
    /// Language-specific accent: SQL placeholders, log levels, HTTP verbs.
    case special
}

/// How a string literal terminates.
public struct StringRule: Sendable {
    public let open: String
    public let close: String
    /// Backslash escapes the closing delimiter (C-family) or not (SQL, where
    /// `''` is the escape instead).
    public let allowsBackslashEscape: Bool
    /// The literal may run past a newline. True for Swift's `"""`, Python's
    /// `'''`, JavaScript backticks; false for ordinary quotes, where an
    /// unterminated string must not swallow the rest of the file.
    public let spansLines: Bool
    /// Doubling the closing delimiter escapes it, SQL style.
    public let allowsDoubledClose: Bool

    public init(
        open: String,
        close: String,
        allowsBackslashEscape: Bool = true,
        spansLines: Bool = false,
        allowsDoubledClose: Bool = false
    ) {
        self.open = open
        self.close = close
        self.allowsBackslashEscape = allowsBackslashEscape
        self.spansLines = spansLines
        self.allowsDoubledClose = allowsDoubledClose
    }
}

/// A block comment delimiter pair.
public struct BlockCommentRule: Sendable {
    public let open: String
    public let close: String
    /// `/* /* */ */` counts as one comment in Swift and Rust, two in C.
    public let nests: Bool

    public init(open: String, close: String, nests: Bool = false) {
        self.open = open
        self.close = close
        self.nests = nests
    }
}

/// Everything the tokeniser needs to know about one language.
public struct LanguageSpec: Sendable {
    public let name: String
    public let keywords: Set<String>
    public let types: Set<String>
    /// Words rendered like keywords but semantically constants: `true`, `nil`.
    public let literals: Set<String>
    public let lineComments: [String]
    public let blockComments: [BlockCommentRule]
    public let strings: [StringRule]
    /// Keyword matching is case-insensitive. True for SQL, false for almost
    /// everything else.
    public let caseInsensitiveKeywords: Bool
    /// Lines starting with these (after leading whitespace) are preprocessor
    /// directives: `#include`, `#!/bin/sh`.
    public let preprocessorPrefixes: [String]
    /// Characters that may appear inside an identifier beyond letters and
    /// digits. `_` everywhere, plus `$` in JavaScript, `-` in Lisp, `@` in SQL.
    public let identifierExtras: Set<Character>
    /// Sigil-prefixed runs highlighted as `.special`: `$1`, `:name`, `@var`.
    public let specialPrefixes: Set<Character>

    /// The two character sets above as UTF-16 units, for the tokenizer's inner
    /// loop: a `Set<UInt16>` probe is a hash of an integer, a `Set<Character>`
    /// probe first builds a `Character` from the scalar.
    let identifierExtraUnits: Set<UInt16>
    let specialPrefixUnits: Set<UInt16>
    /// First UTF-16 unit of every comment and string delimiter. Lets the
    /// tokenizer skip all delimiter probes for the (majority) characters that
    /// cannot start one.
    let delimiterStartUnits: Set<UInt16>

    public init(
        name: String,
        keywords: Set<String>,
        types: Set<String> = [],
        literals: Set<String> = [],
        lineComments: [String] = [],
        blockComments: [BlockCommentRule] = [],
        strings: [StringRule] = [],
        caseInsensitiveKeywords: Bool = false,
        preprocessorPrefixes: [String] = [],
        identifierExtras: Set<Character> = ["_"],
        specialPrefixes: Set<Character> = []
    ) {
        self.name = name
        self.keywords = keywords
        self.types = types
        self.literals = literals
        self.lineComments = lineComments
        self.blockComments = blockComments
        self.strings = strings
        self.caseInsensitiveKeywords = caseInsensitiveKeywords
        self.preprocessorPrefixes = preprocessorPrefixes
        self.identifierExtras = identifierExtras
        self.specialPrefixes = specialPrefixes
        self.identifierExtraUnits = Set(identifierExtras.flatMap { $0.utf16 })
        self.specialPrefixUnits = Set(specialPrefixes.flatMap { $0.utf16 })
        self.delimiterStartUnits = Set(
            (lineComments + blockComments.map(\.open) + strings.map(\.open))
                .compactMap { $0.utf16.first }
        )
    }
}

// MARK: - Shared building blocks

extension LanguageSpec {
    /// `"…"` and `'…'` with backslash escapes: C, Swift, Java, Go, JS, and most
    /// of their descendants.
    public static let cQuotes = [
        StringRule(open: "\"", close: "\""),
        StringRule(open: "'", close: "'")
    ]

    public static let cBlockComment = BlockCommentRule(open: "/*", close: "*/")
    public static let nestingBlockComment = BlockCommentRule(open: "/*", close: "*/", nests: true)
}
