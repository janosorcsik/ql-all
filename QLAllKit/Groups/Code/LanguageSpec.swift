// A rule-driven lexical highlighter instead of tree-sitter or highlight.js: a
// Quick Look extension has a tiny time budget, and this needs no dependencies
// and no cold start. It is lexical only; embedded languages stay plain.

import Foundation

public enum TokenKind: Sendable {
    case keyword
    case type
    case string
    case number
    case comment
    case preprocessor
    /// Language-specific accent: SQL placeholders, log levels, HTTP verbs.
    case special
}

public struct StringRule: Sendable {
    public let open: String
    public let close: String
    public let allowsBackslashEscape: Bool
    /// False for ordinary quotes, so an unterminated string cannot swallow
    /// the rest of the file.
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

public struct LanguageSpec: Sendable {
    public let name: String
    public let keywords: Set<String>
    public let types: Set<String>
    public let literals: Set<String>
    public let lineComments: [String]
    public let blockComments: [BlockCommentRule]
    public let strings: [StringRule]
    public let caseInsensitiveKeywords: Bool
    /// Matched after leading whitespace: `#include`, `#!/bin/sh`.
    public let preprocessorPrefixes: [String]
    /// Identifier characters beyond letters and digits.
    public let identifierExtras: Set<Character>
    /// Sigil-prefixed runs highlighted as `.special`: `$1`, `:name`, `@var`.
    public let specialPrefixes: Set<Character>

    /// UTF-16 copies for the tokenizer's hot loop, avoiding `Character` builds.
    let identifierExtraUnits: Set<UInt16>
    let specialPrefixUnits: Set<UInt16>
    /// Lets the tokenizer skip delimiter probes for characters that cannot
    /// start one.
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
    public static let cQuotes = [
        StringRule(open: "\"", close: "\""),
        StringRule(open: "'", close: "'")
    ]

    public static let cBlockComment = BlockCommentRule(open: "/*", close: "*/")
    public static let nestingBlockComment = BlockCommentRule(open: "/*", close: "*/", nests: true)
}
