//
//  Languages.swift
//  QLAllKit
//
//  The language table. One LanguageSpec per family, plus the extension and
//  basename maps that pick between them.
//
//  Related languages share a spec on purpose. C, C++, Objective-C and CUDA all
//  get the C spec with a union of their keywords: a lexical highlighter cannot
//  tell them apart anyway, and a keyword that belongs to the sibling language
//  showing up bold is a far smaller error than the whole file rendering flat.
//

import Foundation

public enum Languages {

    // MARK: C family

    public static let c = LanguageSpec(
        name: "C",
        keywords: [
            "auto", "break", "case", "const", "continue", "default", "do", "else", "enum",
            "extern", "for", "goto", "if", "inline", "register", "restrict", "return",
            "sizeof", "static", "struct", "switch", "typedef", "union", "volatile", "while",
            "_Atomic", "_Bool", "_Generic", "_Noreturn", "_Static_assert", "_Thread_local",
            // C++
            "alignas", "alignof", "and", "catch", "class", "concept", "constexpr", "consteval",
            "const_cast", "decltype", "delete", "dynamic_cast", "explicit", "export", "friend",
            "mutable", "namespace", "new", "noexcept", "not", "operator", "or", "private",
            "protected", "public", "reinterpret_cast", "requires", "static_assert",
            "static_cast", "template", "this", "throw", "try", "typeid", "typename", "using",
            "virtual", "co_await", "co_return", "co_yield",
            // Objective-C
            "@interface", "@implementation", "@property", "@synthesize", "@end", "@selector",
            "@class", "@protocol", "@autoreleasepool", "@synchronized", "@try", "@catch",
            "@finally", "@throw", "id", "nonatomic", "atomic", "strong", "weak", "copy",
            "assign", "readonly", "readwrite", "instancetype", "in", "out", "inout",
            // CUDA
            "__global__", "__device__", "__host__", "__shared__", "__constant__"
        ],
        types: [
            "bool", "char", "char8_t", "char16_t", "char32_t", "double", "float", "int",
            "long", "short", "signed", "unsigned", "void", "wchar_t", "size_t", "ssize_t",
            "ptrdiff_t", "intptr_t", "uintptr_t",
            "int8_t", "int16_t", "int32_t", "int64_t",
            "uint8_t", "uint16_t", "uint32_t", "uint64_t",
            "NSInteger", "NSUInteger", "CGFloat", "BOOL", "SEL", "Class", "IMP",
            "std", "string", "vector", "map", "set", "pair", "optional", "shared_ptr",
            "unique_ptr", "weak_ptr", "array", "tuple", "span", "string_view"
        ],
        literals: ["true", "false", "NULL", "nullptr", "nil", "Nil", "YES", "NO"],
        lineComments: ["//"],
        blockComments: [LanguageSpec.cBlockComment],
        strings: LanguageSpec.cQuotes,
        preprocessorPrefixes: ["#include", "#define", "#ifdef", "#ifndef", "#endif", "#if",
                               "#else", "#elif", "#pragma", "#import", "#undef", "#error",
                               "#warning", "#line"],
        identifierExtras: ["_", "@", "$"]
    )

    public static let swift = LanguageSpec(
        name: "Swift",
        keywords: [
            "associatedtype", "actor", "async", "await", "borrowing", "break", "case", "catch",
            "class", "consuming", "continue", "convenience", "default", "defer", "deinit",
            "didSet", "do", "dynamic", "each", "else", "enum", "extension", "fallthrough",
            "fileprivate", "final", "for", "func", "get", "guard", "if", "import", "in",
            "indirect", "infix", "init", "inout", "internal", "is", "lazy", "let", "macro",
            "mutating", "nonisolated", "nonmutating", "open", "operator", "optional",
            "override", "package", "postfix", "precedencegroup", "prefix", "private",
            "protocol", "public", "repeat", "required", "rethrows", "return", "sending",
            "set", "some", "static", "struct", "subscript", "super", "switch", "throw",
            "throws", "try", "typealias", "unowned", "var", "weak", "where", "while",
            "willSet", "yield", "any", "consume", "copy", "discard"
        ],
        types: [
            "Any", "AnyObject", "Array", "Bool", "Character", "Data", "Date", "Dictionary",
            "Double", "Error", "Float", "Int", "Int8", "Int16", "Int32", "Int64",
            "Never", "Optional", "Result", "Self", "Sendable", "Set", "String", "Substring",
            "Task", "UInt", "UInt8", "UInt16", "UInt32", "UInt64", "URL", "Void",
            "Codable", "Decodable", "Encodable", "Equatable", "Hashable", "Comparable",
            "Identifiable", "Collection", "Sequence", "Iterator", "CGFloat", "CGRect",
            "CGSize", "CGPoint", "View", "Text", "Image", "Color", "Actor", "MainActor"
        ],
        literals: ["true", "false", "nil"],
        lineComments: ["//"],
        blockComments: [LanguageSpec.nestingBlockComment],
        strings: [
            StringRule(open: "\"\"\"", close: "\"\"\"", spansLines: true),
            StringRule(open: "#\"", close: "\"#", allowsBackslashEscape: false),
            StringRule(open: "\"", close: "\"")
        ],
        preprocessorPrefixes: ["#if", "#else", "#elseif", "#endif", "#warning", "#error",
                               "#available", "#selector", "#keyPath", "#!"],
        identifierExtras: ["_", "$"]
    )

    public static let java = LanguageSpec(
        name: "Java",
        keywords: [
            "abstract", "assert", "break", "case", "catch", "class", "const", "continue",
            "default", "do", "else", "enum", "extends", "final", "finally", "for", "goto",
            "if", "implements", "import", "instanceof", "interface", "native", "new",
            "package", "permits", "private", "protected", "public", "record", "return",
            "sealed", "static", "strictfp", "super", "switch", "synchronized", "this",
            "throw", "throws", "transient", "try", "var", "volatile", "while", "yield",
            // Kotlin
            "actual", "annotation", "as", "by", "companion", "constructor", "crossinline",
            "data", "delegate", "dynamic", "expect", "external", "fun", "get", "in",
            "infix", "init", "inline", "inner", "internal", "is", "lateinit", "noinline",
            "object", "open", "operator", "out", "override", "reified", "sealed", "set",
            "suspend", "tailrec", "typealias", "val", "vararg", "when", "where",
            // Scala / Groovy
            "case", "def", "extends", "forSome", "implicit", "lazy", "match", "trait",
            "with", "yield", "given", "using", "then", "end"
        ],
        types: [
            "boolean", "byte", "char", "double", "float", "int", "long", "short", "void",
            "Boolean", "Byte", "Character", "Double", "Float", "Integer", "Long", "Short",
            "String", "Object", "List", "Map", "Set", "Array", "ArrayList", "HashMap",
            "HashSet", "Optional", "Stream", "Exception", "RuntimeException", "Throwable",
            "Any", "Unit", "Nothing", "Int", "Number", "Sequence", "Collection", "Iterable"
        ],
        literals: ["true", "false", "null", "None"],
        lineComments: ["//"],
        blockComments: [LanguageSpec.cBlockComment],
        strings: [
            StringRule(open: "\"\"\"", close: "\"\"\"", spansLines: true),
            StringRule(open: "\"", close: "\""),
            StringRule(open: "'", close: "'")
        ],
        identifierExtras: ["_", "$"]
    )

    public static let csharp = LanguageSpec(
        name: "C#",
        keywords: [
            "abstract", "as", "async", "await", "base", "break", "case", "catch", "checked",
            "class", "const", "continue", "default", "delegate", "do", "else", "enum",
            "event", "explicit", "extern", "finally", "fixed", "for", "foreach", "get",
            "goto", "if", "implicit", "in", "init", "interface", "internal", "is", "lock",
            "namespace", "new", "operator", "out", "override", "params", "partial",
            "private", "protected", "public", "readonly", "record", "ref", "return",
            "sealed", "set", "sizeof", "stackalloc", "static", "struct", "switch", "this",
            "throw", "try", "typeof", "unchecked", "unsafe", "using", "value", "var",
            "virtual", "volatile", "when", "where", "while", "with", "yield", "nameof"
        ],
        types: [
            "bool", "byte", "char", "decimal", "double", "dynamic", "float", "int", "long",
            "nint", "nuint", "object", "sbyte", "short", "string", "uint", "ulong",
            "ushort", "void", "Task", "List", "Dictionary", "IEnumerable", "IList",
            "Span", "Memory", "Nullable", "Action", "Func", "Exception"
        ],
        literals: ["true", "false", "null"],
        lineComments: ["//"],
        blockComments: [LanguageSpec.cBlockComment],
        strings: [
            StringRule(open: "@\"", close: "\"", allowsBackslashEscape: false,
                       spansLines: true, allowsDoubledClose: true),
            StringRule(open: "$\"", close: "\""),
            StringRule(open: "\"", close: "\""),
            StringRule(open: "'", close: "'")
        ],
        preprocessorPrefixes: ["#region", "#endregion", "#if", "#else", "#elif", "#endif",
                               "#define", "#undef", "#pragma", "#nullable", "#warning", "#error"]
    )

    public static let go = LanguageSpec(
        name: "Go",
        keywords: [
            "break", "case", "chan", "const", "continue", "default", "defer", "else",
            "fallthrough", "for", "func", "go", "goto", "if", "import", "interface",
            "map", "package", "range", "return", "select", "struct", "switch", "type", "var"
        ],
        types: [
            "any", "bool", "byte", "comparable", "complex64", "complex128", "error",
            "float32", "float64", "int", "int8", "int16", "int32", "int64", "rune",
            "string", "uint", "uint8", "uint16", "uint32", "uint64", "uintptr",
            "make", "new", "len", "cap", "append", "copy", "delete", "panic", "recover"
        ],
        literals: ["true", "false", "nil", "iota"],
        lineComments: ["//"],
        blockComments: [LanguageSpec.cBlockComment],
        strings: [
            StringRule(open: "`", close: "`", allowsBackslashEscape: false, spansLines: true),
            StringRule(open: "\"", close: "\""),
            StringRule(open: "'", close: "'")
        ]
    )

    public static let rust = LanguageSpec(
        name: "Rust",
        keywords: [
            "as", "async", "await", "break", "const", "continue", "crate", "dyn", "else",
            "enum", "extern", "fn", "for", "if", "impl", "in", "let", "loop", "match",
            "mod", "move", "mut", "pub", "ref", "return", "self", "Self", "static",
            "struct", "super", "trait", "type", "unsafe", "use", "where", "while",
            "macro_rules", "union", "yield"
        ],
        types: [
            "bool", "char", "f32", "f64", "i8", "i16", "i32", "i64", "i128", "isize",
            "str", "u8", "u16", "u32", "u64", "u128", "usize", "String", "Vec", "Box",
            "Option", "Result", "HashMap", "HashSet", "BTreeMap", "Rc", "Arc", "RefCell",
            "Cell", "Mutex", "RwLock", "Cow", "Iterator", "Into", "From", "Default"
        ],
        literals: ["true", "false", "None", "Some", "Ok", "Err"],
        lineComments: ["//"],
        blockComments: [LanguageSpec.nestingBlockComment],
        strings: [
            StringRule(open: "r#\"", close: "\"#", allowsBackslashEscape: false, spansLines: true),
            StringRule(open: "\"", close: "\"", spansLines: true),
            StringRule(open: "'", close: "'")
        ],
        preprocessorPrefixes: ["#!"]
    )

    // MARK: Scripting

    public static let python = LanguageSpec(
        name: "Python",
        keywords: [
            "and", "as", "assert", "async", "await", "break", "class", "continue", "def",
            "del", "elif", "else", "except", "finally", "for", "from", "global", "if",
            "import", "in", "is", "lambda", "match", "nonlocal", "not", "or", "pass",
            "raise", "return", "try", "while", "with", "yield", "case"
        ],
        types: [
            "bool", "bytes", "complex", "dict", "float", "frozenset", "int", "list",
            "object", "set", "str", "tuple", "type", "Any", "Optional", "Union", "List",
            "Dict", "Tuple", "Set", "Callable", "Iterator", "Iterable", "Sequence",
            "self", "cls", "print", "len", "range", "enumerate", "zip", "open", "super",
            "isinstance", "issubclass", "getattr", "setattr", "hasattr"
        ],
        literals: ["True", "False", "None", "NotImplemented", "Ellipsis"],
        lineComments: ["#"],
        strings: [
            StringRule(open: "\"\"\"", close: "\"\"\"", spansLines: true),
            StringRule(open: "'''", close: "'''", spansLines: true),
            StringRule(open: "\"", close: "\""),
            StringRule(open: "'", close: "'")
        ],
        preprocessorPrefixes: ["#!"],
        specialPrefixes: ["@"]
    )

    public static let ruby = LanguageSpec(
        name: "Ruby",
        keywords: [
            "alias", "and", "begin", "break", "case", "class", "def", "defined?", "do",
            "else", "elsif", "end", "ensure", "for", "if", "in", "module", "next", "not",
            "or", "redo", "rescue", "retry", "return", "self", "super", "then", "undef",
            "unless", "until", "when", "while", "yield", "require", "require_relative",
            "include", "extend", "attr_accessor", "attr_reader", "attr_writer", "lambda",
            "proc", "raise", "puts", "print", "p", "loop", "new", "private", "protected",
            "public", "protected", "freeze", "each", "map", "select", "reject"
        ],
        types: ["Array", "Hash", "String", "Symbol", "Integer", "Float", "Range", "Struct",
                "Class", "Module", "Proc", "Exception", "StandardError", "Comparable",
                "Enumerable", "Kernel", "Object"],
        literals: ["true", "false", "nil", "__FILE__", "__LINE__", "__dir__"],
        lineComments: ["#"],
        blockComments: [BlockCommentRule(open: "=begin", close: "=end")],
        strings: [
            StringRule(open: "\"", close: "\""),
            StringRule(open: "'", close: "'"),
            StringRule(open: "`", close: "`")
        ],
        preprocessorPrefixes: ["#!"],
        identifierExtras: ["_", "?", "!"],
        specialPrefixes: ["@", "$", ":"]
    )

    public static let php = LanguageSpec(
        name: "PHP",
        keywords: [
            "abstract", "and", "array", "as", "break", "callable", "case", "catch", "class",
            "clone", "const", "continue", "declare", "default", "do", "echo", "else",
            "elseif", "empty", "enddeclare", "endfor", "endforeach", "endif", "endswitch",
            "endwhile", "enum", "extends", "final", "finally", "fn", "for", "foreach",
            "function", "global", "goto", "if", "implements", "include", "include_once",
            "instanceof", "insteadof", "interface", "isset", "list", "match", "namespace",
            "new", "or", "print", "private", "protected", "public", "readonly", "require",
            "require_once", "return", "static", "switch", "throw", "trait", "try", "unset",
            "use", "var", "while", "xor", "yield"
        ],
        types: ["bool", "float", "int", "iterable", "mixed", "never", "object", "string",
                "void", "self", "parent", "Closure", "Generator", "Exception", "Throwable"],
        literals: ["true", "false", "null", "TRUE", "FALSE", "NULL"],
        lineComments: ["//", "#"],
        blockComments: [LanguageSpec.cBlockComment],
        strings: LanguageSpec.cQuotes,
        specialPrefixes: ["$"]
    )

    public static let shell = LanguageSpec(
        name: "Shell",
        keywords: [
            "alias", "bg", "bind", "break", "builtin", "case", "cd", "command", "compgen",
            "complete", "continue", "declare", "do", "done", "echo", "elif", "else",
            "esac", "eval", "exec", "exit", "export", "fg", "fi", "for", "function",
            "getopts", "hash", "if", "in", "jobs", "kill", "let", "local", "logout",
            "printf", "pwd", "read", "readonly", "return", "select", "set", "shift",
            "shopt", "source", "test", "then", "time", "trap", "type", "typeset",
            "ulimit", "umask", "unalias", "unset", "until", "wait", "while",
            "sudo", "chmod", "chown", "mkdir", "rm", "cp", "mv", "ln", "cat", "grep",
            "sed", "awk", "find", "xargs", "curl", "wget", "git", "make", "docker"
        ],
        literals: ["true", "false"],
        lineComments: ["#"],
        strings: [
            StringRule(open: "\"", close: "\"", spansLines: true),
            StringRule(open: "'", close: "'", allowsBackslashEscape: false, spansLines: true)
        ],
        preprocessorPrefixes: ["#!"],
        specialPrefixes: ["$"]
    )

    /// Plain-source view of LaTeX: `%` comments, `\\command` runs in the
    /// sigil colour, `$` and `&` mark maths and table cells. The document
    /// interpreter and maths renderer this replaced were used too rarely to
    /// carry a dependency for; a PDF is what a real look at a .tex wants.
    public static let latex = LanguageSpec(
        name: "LaTeX",
        keywords: [],
        literals: [],
        lineComments: ["%"],
        strings: [],
        specialPrefixes: ["\\", "$", "&"]
    )

    public static let lua = LanguageSpec(
        name: "Lua",
        keywords: ["and", "break", "do", "else", "elseif", "end", "for", "function", "goto",
                   "if", "in", "local", "not", "or", "repeat", "return", "then", "until",
                   "while", "require", "pcall", "ipairs", "pairs", "print", "self"],
        types: ["string", "table", "math", "io", "os", "coroutine", "debug"],
        literals: ["true", "false", "nil"],
        lineComments: ["--"],
        blockComments: [BlockCommentRule(open: "--[[", close: "]]")],
        strings: [
            StringRule(open: "[[", close: "]]", allowsBackslashEscape: false, spansLines: true),
            StringRule(open: "\"", close: "\""),
            StringRule(open: "'", close: "'")
        ],
        preprocessorPrefixes: ["#!"]
    )

    public static let perl = LanguageSpec(
        name: "Perl",
        keywords: ["my", "our", "local", "sub", "package", "use", "no", "require", "if",
                   "elsif", "else", "unless", "while", "until", "for", "foreach", "do",
                   "last", "next", "redo", "return", "given", "when", "default", "print",
                   "printf", "say", "die", "warn", "eval", "bless", "ref", "wantarray",
                   "defined", "undef", "exists", "delete", "scalar", "keys", "values"],
        lineComments: ["#"],
        strings: LanguageSpec.cQuotes,
        preprocessorPrefixes: ["#!"],
        specialPrefixes: ["$", "@", "%"]
    )

    public static let powershell = LanguageSpec(
        name: "PowerShell",
        keywords: [
            "function", "param", "if", "elseif", "else", "foreach", "for", "while", "switch",
            "return", "begin", "process", "end", "do", "until", "break", "continue", "try",
            "catch", "finally", "throw", "trap", "class", "enum", "in", "not", "and", "or"
        ],
        literals: ["$true", "$false", "$null"],
        lineComments: ["#"],
        blockComments: [BlockCommentRule(open: "<#", close: "#>")],
        strings: [
            StringRule(open: "\"", close: "\""),
            StringRule(open: "'", close: "'", allowsBackslashEscape: false)
        ],
        preprocessorPrefixes: ["#!", "#requires"],
        specialPrefixes: ["$"]
    )

    // MARK: Infra-as-code

    public static let bicep = LanguageSpec(
        name: "Bicep",
        keywords: [
            "param", "var", "resource", "module", "output", "targetScope", "if", "for",
            "func", "type", "import", "metadata", "existing"
        ],
        types: ["string", "int", "bool", "object", "array"],
        lineComments: ["//"],
        blockComments: [LanguageSpec.cBlockComment],
        strings: [StringRule(open: "'", close: "'")]
    )

    // MARK: Web

    public static let javascript = LanguageSpec(
        name: "JavaScript",
        keywords: [
            "as", "async", "await", "break", "case", "catch", "class", "const", "continue",
            "debugger", "declare", "default", "delete", "do", "else", "enum", "export",
            "extends", "finally", "for", "from", "function", "get", "if", "implements",
            "import", "in", "instanceof", "interface", "let", "new", "of", "package",
            "private", "protected", "public", "readonly", "return", "satisfies", "set",
            "static", "super", "switch", "this", "throw", "try", "type", "typeof", "var",
            "void", "while", "with", "yield", "abstract", "override", "namespace",
            "keyof", "infer", "asserts", "is", "out", "accessor", "using"
        ],
        types: [
            "any", "bigint", "boolean", "never", "number", "object", "string", "symbol",
            "unknown", "Array", "Boolean", "Date", "Error", "Function", "JSON", "Map",
            "Math", "Number", "Object", "Promise", "Proxy", "RegExp", "Set", "String",
            "Symbol", "WeakMap", "WeakSet", "Record", "Partial", "Required", "Readonly",
            "Pick", "Omit", "Exclude", "Extract", "ReturnType", "Awaited", "console"
        ],
        literals: ["true", "false", "null", "undefined", "NaN", "Infinity", "globalThis"],
        lineComments: ["//"],
        blockComments: [LanguageSpec.cBlockComment],
        strings: [
            StringRule(open: "`", close: "`", spansLines: true),
            StringRule(open: "\"", close: "\""),
            StringRule(open: "'", close: "'")
        ],
        preprocessorPrefixes: ["#!"],
        identifierExtras: ["_", "$"],
        specialPrefixes: ["@"]
    )

    /// Single-file components: JavaScript, plus `<!-- -->` so comments in the
    /// `<template>` half are coloured too. The markup itself stays plain — a
    /// lexical highlighter cannot switch grammars halfway down the file.
    public static let component = LanguageSpec(
        name: "Component",
        keywords: javascript.keywords,
        types: javascript.types,
        literals: javascript.literals,
        lineComments: javascript.lineComments,
        blockComments: javascript.blockComments + [BlockCommentRule(open: "<!--", close: "-->")],
        strings: javascript.strings,
        identifierExtras: javascript.identifierExtras,
        specialPrefixes: javascript.specialPrefixes
    )

    public static let css = LanguageSpec(
        name: "CSS",
        keywords: [
            "align-items", "animation", "background", "border", "bottom", "box-shadow",
            "color", "content", "cursor", "display", "flex", "float", "font", "gap",
            "grid", "height", "justify-content", "left", "margin", "max-width", "min-width",
            "opacity", "outline", "overflow", "padding", "position", "right", "top",
            "transform", "transition", "visibility", "width", "z-index", "important",
            "from", "to", "and", "not", "only", "screen", "print"
        ],
        types: ["absolute", "auto", "block", "border-box", "center", "column", "fixed",
                "hidden", "inherit", "initial", "inline", "inline-block", "none", "relative",
                "row", "solid", "static", "sticky", "transparent", "unset", "var", "calc",
                "rgb", "rgba", "hsl", "hsla", "url", "linear-gradient"],
        blockComments: [LanguageSpec.cBlockComment],
        strings: LanguageSpec.cQuotes,
        preprocessorPrefixes: ["@import", "@media", "@keyframes", "@font-face", "@supports",
                               "@charset", "@layer", "@container", "@property"],
        identifierExtras: ["_", "-"]
    )

    public static let markup = LanguageSpec(
        name: "XML",
        keywords: [],
        lineComments: [],
        blockComments: [BlockCommentRule(open: "<!--", close: "-->")],
        strings: LanguageSpec.cQuotes,
        preprocessorPrefixes: ["<?xml", "<!DOCTYPE"],
        identifierExtras: ["_", "-", ":"]
    )

    // MARK: Data and configuration

    public static let json = LanguageSpec(
        name: "JSON",
        keywords: [],
        literals: ["true", "false", "null"],
        lineComments: ["//"],                       // JSONC / JSON5
        blockComments: [LanguageSpec.cBlockComment],
        strings: LanguageSpec.cQuotes
    )

    public static let yaml = LanguageSpec(
        name: "YAML",
        keywords: [],
        literals: ["true", "false", "null", "yes", "no", "on", "off", "~"],
        lineComments: ["#"],
        strings: LanguageSpec.cQuotes,
        preprocessorPrefixes: ["---", "..."],
        identifierExtras: ["_", "-"],
        specialPrefixes: ["&", "*"]
    )

    public static let toml = LanguageSpec(
        name: "TOML",
        keywords: [],
        literals: ["true", "false"],
        lineComments: ["#", ";"],
        strings: [
            StringRule(open: "\"\"\"", close: "\"\"\"", spansLines: true),
            StringRule(open: "'''", close: "'''", spansLines: true),
            StringRule(open: "\"", close: "\""),
            StringRule(open: "'", close: "'", allowsBackslashEscape: false)
        ],
        identifierExtras: ["_", "-"]
    )

    // MARK: SQL — explicitly requested

    public static let sql = LanguageSpec(
        name: "SQL",
        keywords: [
            "ADD", "ALL", "ALTER", "ANALYZE", "AND", "ANY", "AS", "ASC", "ATTACH", "BEGIN",
            "BETWEEN", "BY", "CASCADE", "CASE", "CAST", "CHECK", "COLLATE", "COLUMN",
            "COMMENT", "COMMIT", "CONFLICT", "CONSTRAINT", "CREATE", "CROSS", "CUBE",
            "CURRENT", "DATABASE", "DECLARE", "DEFAULT", "DEFERRABLE", "DELETE", "DESC",
            "DISTINCT", "DO", "DROP", "EACH", "ELSE", "END", "ESCAPE", "EXCEPT", "EXCLUDE",
            "EXECUTE", "EXISTS", "EXPLAIN", "FETCH", "FILTER", "FOLLOWING", "FOR", "FOREIGN",
            "FROM", "FULL", "FUNCTION", "GRANT", "GROUP", "GROUPING", "HAVING", "IF",
            "IGNORE", "IN", "INDEX", "INNER", "INSERT", "INTERSECT", "INTO", "IS", "JOIN",
            "KEY", "LATERAL", "LEFT", "LIKE", "LIMIT", "MATERIALIZED", "MERGE", "NATURAL",
            "NOT", "NULLS", "OFFSET", "ON", "OR", "ORDER", "OUTER", "OVER", "PARTITION",
            "PRECEDING", "PRIMARY", "PROCEDURE", "RANGE", "RECURSIVE", "REFERENCES",
            "RELEASE", "RENAME", "REPLACE", "RESTRICT", "RETURNING", "REVOKE", "RIGHT",
            "ROLLBACK", "ROLLUP", "ROW", "ROWS", "SAVEPOINT", "SCHEMA", "SELECT", "SET",
            "SOME", "TABLE", "TEMP", "TEMPORARY", "THEN", "TO", "TRANSACTION", "TRIGGER",
            "TRUNCATE", "UNBOUNDED", "UNION", "UNIQUE", "UPDATE", "UPSERT", "USING",
            "VACUUM", "VALUES", "VIEW", "WHEN", "WHERE", "WINDOW", "WITH", "WITHOUT"
        ],
        types: [
            "ARRAY", "BIGINT", "BINARY", "BIT", "BLOB", "BOOL", "BOOLEAN", "BYTEA", "CHAR",
            "CHARACTER", "CLOB", "DATE", "DATETIME", "DECIMAL", "DOUBLE", "ENUM", "FLOAT",
            "INET", "INT", "INT2", "INT4", "INT8", "INTEGER", "INTERVAL", "JSON", "JSONB",
            "MONEY", "NUMERIC", "NVARCHAR", "PRECISION", "REAL", "SERIAL", "SMALLINT",
            "TEXT", "TIME", "TIMESTAMP", "TIMESTAMPTZ", "TINYINT", "UUID", "VARBINARY",
            "VARCHAR", "XML", "YEAR",
            // aggregates and window functions read as types visually: they are
            // the second most scannable thing in a query after the clauses
            "AVG", "COALESCE", "CONCAT", "COUNT", "CUME_DIST", "DENSE_RANK", "EXTRACT",
            "FIRST_VALUE", "GREATEST", "LAG", "LAST_VALUE", "LEAD", "LEAST", "LENGTH",
            "LOWER", "MAX", "MIN", "NTILE", "NULLIF", "PERCENT_RANK", "RANK", "ROUND",
            "ROW_NUMBER", "SUBSTRING", "SUM", "TRIM", "UPPER"
        ],
        literals: ["NULL", "TRUE", "FALSE", "UNKNOWN", "CURRENT_DATE", "CURRENT_TIME",
                   "CURRENT_TIMESTAMP", "CURRENT_USER", "SESSION_USER", "LOCALTIME"],
        lineComments: ["--", "#"],
        blockComments: [LanguageSpec.cBlockComment],
        strings: [
            // Single quotes are string literals and doubling escapes them.
            // Backslash does not: 'C:\path\' is a complete, valid literal.
            StringRule(open: "'", close: "'", allowsBackslashEscape: false,
                       spansLines: true, allowsDoubledClose: true),
            // Double quotes and backticks delimit identifiers, not strings, but
            // colouring them as strings still separates them from the keywords,
            // which is the point.
            StringRule(open: "\"", close: "\"", allowsBackslashEscape: false,
                       allowsDoubledClose: true),
            StringRule(open: "`", close: "`", allowsBackslashEscape: false)
        ],
        caseInsensitiveKeywords: true,
        identifierExtras: ["_", "#"],
        // $1 (Postgres), :name (named), @var (T-SQL), #temp (T-SQL temp table)
        specialPrefixes: ["$", ":", "@", "#"]
    )

    // MARK: Lookup

    /// Extension to language. Lowercased keys.
    public static let byExtension: [String: LanguageSpec] = {
        var table: [String: LanguageSpec] = [:]
        func map(_ spec: LanguageSpec, _ extensions: [String]) {
            for ext in extensions { table[ext] = spec }
        }

        map(c, ["c", "h", "cc", "cpp", "cxx", "c++", "hpp", "hxx", "h++", "hh", "inl",
                "ipp", "tpp", "tcc", "m", "mm", "cu", "cuh", "metal", "glsl", "frag",
                "vert", "comp", "hlsl", "ino", "pde"])
        map(swift, ["swift"])
        map(java, ["java", "kt", "kts", "scala", "sc", "groovy", "gradle", "gvy", "jsp",
                   "aidl"])
        map(csharp, ["cs", "csx", "fs", "fsx", "fsi"])
        map(go, ["go"])
        map(rust, ["rs"])
        map(python, ["py", "pyi", "pyw", "py3", "pyx", "pxd", "rpy", "sage", "bzl"])
        map(ruby, ["rb", "rbw", "rake", "gemspec", "podspec", "ru", "erb"])
        map(php, ["php", "php3", "php4", "php5", "php7", "php8", "phtml", "phps"])
        map(shell, ["sh", "bash", "zsh", "ksh", "csh", "tcsh", "fish", "ash", "dash",
                    "command", "bashrc", "zshrc", "profile", "env", "envrc", "install",
                    "ebuild", "bats"])
        map(lua, ["lua", "luau", "rockspec"])
        map(latex, ["tex", "latex", "ltx", "sty", "cls", "bib"])
        map(perl, ["pl", "pm", "pod", "t", "psgi"])
        map(javascript, ["js", "jsx", "mjs", "cjs", "ts", "tsx", "mts", "cts",
                         "es", "es6", "dart", "as", "haxe", "hx",
                         "sol", "zig", "nim", "v", "gs", "jsonnet", "libsonnet"])
        map(component, ["vue", "svelte", "astro"])
        map(css, ["css", "scss", "sass", "less", "styl", "pcss", "postcss"])
        map(markup, ["xml", "html", "htm", "xhtml", "svg", "plist", "entitlements",
                     "storyboard", "xib", "xsd", "xsl", "xslt", "wsdl", "rss", "atom",
                     "pom", "csproj", "vbproj", "fsproj", "vcxproj", "props", "targets",
                     "nuspec", "resx", "config", "tld", "jelly", "mxml", "ui", "qrc",
                     "kml", "gpx", "dae", "graphml", "opml", "webmanifest",
                     // docs/08 §9.5: MS-ecosystem markup, reusing the XML/HTML
                     // spec as-is - cshtml's @-code islands stay uncoloured,
                     // which is an accepted trade-off (no razor tokeniser).
                     "xaml", "cshtml", "razor"])
        map(json, ["json", "json5", "jsonc", "jsonl", "ndjson", "geojson", "topojson",
                   "har", "ipynb", "map", "avsc", "code-workspace", "resolved"])
        map(yaml, ["yaml", "yml", "cff", "clang-format", "clang-tidy", "eslintrc",
                   "prettierrc", "stylelintrc", "yamllint"])
        map(toml, ["toml", "ini", "cfg", "conf", "properties", "editorconfig", "gitconfig",
                   "npmrc", "flake8", "pylintrc", "inf", "reg", "desktop", "service",
                   "spec", "tf", "tfvars", "hcl", "nomad", "sentinel"])
        map(sql, ["sql", "ddl", "dml", "psql", "pgsql", "mysql", "sqlite", "plsql",
                  "tsql", "hql", "cql", "prql"])
        map(powershell, ["ps1", "psm1", "psd1"])
        map(bicep, ["bicep"])

        return table
    }()

    /// Files with no extension, or whose whole name carries the meaning.
    /// Matched case-sensitively first, then lowercased.
    public static let byBasename: [String: LanguageSpec] = [
        "Makefile": shell, "makefile": shell, "GNUmakefile": shell, "BSDmakefile": shell,
        "Dockerfile": shell, "Containerfile": shell, "Vagrantfile": ruby,
        "Gemfile": ruby, "Rakefile": ruby, "Podfile": ruby, "Fastfile": ruby,
        "Appfile": ruby, "Matchfile": ruby, "Berksfile": ruby, "Guardfile": ruby,
        "Brewfile": ruby, "Capfile": ruby, "Thorfile": ruby,
        "CMakeLists.txt": shell, "Kconfig": shell, "PKGBUILD": shell, "APKBUILD": shell,
        "Pipfile": toml, "Cargo.lock": toml, "Gopkg.lock": toml, "poetry.lock": toml,
        "go.mod": go, "go.work": go,
        "Procfile": yaml, "Jenkinsfile": java, "Justfile": shell, "justfile": shell,
        "BUILD": python, "WORKSPACE": python, "BUILD.bazel": python,
        ".bashrc": shell, ".bash_profile": shell, ".bash_login": shell,
        ".bash_logout": shell, ".bash_aliases": shell, ".zshrc": shell,
        ".zshenv": shell, ".zprofile": shell, ".zlogin": shell, ".zlogout": shell,
        ".profile": shell, ".inputrc": shell, ".env": shell, ".envrc": shell,
        ".gitignore": shell, ".gitattributes": shell, ".dockerignore": shell,
        ".npmignore": shell, ".eslintignore": shell, ".prettierignore": shell,
        ".editorconfig": toml, ".gitconfig": toml, ".gitmodules": toml,
        ".npmrc": toml, ".curlrc": toml, ".wgetrc": toml,
        ".vimrc": lua, ".gvimrc": lua
    ]

    /// Picks a language for a file. Basename first, because `Makefile` and
    /// `.env` carry their meaning in the whole name; then extension.
    public static func spec(forFileNamed name: String) -> LanguageSpec? {
        if let exact = byBasename[name] { return exact }
        if let lowered = byBasename[name.lowercased()] { return lowered }

        // Dotfiles like `.eslintrc.json` should resolve on `json`, and
        // `archive.tar.gz` on `gz`, so the *last* component wins.
        let ext = (name as NSString).pathExtension.lowercased()
        if !ext.isEmpty, let spec = byExtension[ext] { return spec }

        // A bare dotfile has no path extension at all: `.eslintrc` reads as a
        // file named `.eslintrc` with an empty extension, so retry on the stem.
        if name.hasPrefix("."), !name.dropFirst().contains(".") {
            let stem = String(name.dropFirst()).lowercased()
            if let spec = byExtension[stem] { return spec }
        }
        return nil
    }

    /// Spellings that only ever show up as a fenced-code-block info string.
    ///
    /// Markdown authors write ```` ```bash ```` and ```` ```python ````, never
    /// ```` ```sh ```` consistently, so the extension table alone misses most
    /// blocks. Anything already covered by `byExtension` (`swift`, `py`, `go`,
    /// `rs`, `sql`, `json`, …) is deliberately absent here.
    static let byLanguageName: [String: LanguageSpec] = [
        "c++": c, "objective-c": c, "objectivec": c, "objc": c, "cuda": c,
        "csharp": csharp, "c#": csharp, "fsharp": csharp, "f#": csharp,
        "golang": go,
        "python3": python, "py3": python,
        "shell": shell, "bash": shell, "zsh": shell, "sh": shell,
        "latex": latex, "tex": latex,
        "console": shell, "shell-session": shell, "terminal": shell,
        "javascript": javascript, "typescript": javascript, "node": javascript,
        "jsx": javascript, "tsx": javascript, "ecmascript": javascript,
        "html": markup, "xhtml": markup, "svg": markup, "plist": markup,
        "xml": markup, "vue": component, "svelte": component,
        "kotlin": java, "scala": java, "groovy": java, "gradle": java,
        "postgres": sql, "postgresql": sql, "psql": sql, "mysql": sql,
        "sqlite": sql, "plsql": sql, "tsql": sql,
        "yml": yaml, "jsonc": json, "json5": json, "jsonl": json,
        "dockerfile": shell, "docker": shell, "makefile": shell,
        "ini": toml, "cfg": toml, "conf": toml, "properties": toml,
        "scss": css, "sass": css, "less": css,
        "rb": ruby, "rails": ruby,
        "pl": perl, "raku": perl
    ]

    /// Resolves a fenced code block's info string, e.g. ```` ```swift ````.
    ///
    /// The info string may carry attributes after the language
    /// (```` ```swift showLineNumbers ````), so only the first word counts.
    public static func spec(forLanguageName name: String) -> LanguageSpec? {
        let token = name
            .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," || $0 == "{" })
            .first
            .map { String($0).lowercased() }
        guard let token, !token.isEmpty else { return nil }
        return byLanguageName[token] ?? byExtension[token]
    }
}
