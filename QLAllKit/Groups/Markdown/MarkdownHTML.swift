import AppKit
internal import libxml2

/// The raw HTML of a Markdown document, cut into tags and the text between
/// them.
///
/// A tokeniser and nothing more, on purpose. CommonMark hands HTML over in
/// pieces: `<details>` is one block, the Markdown inside it is ordinary
/// Markdown, and `</details>` arrives as another block three siblings later.
/// A parser that wants a tree would close the first piece on its own and
/// have nothing to attach the last one to; `MarkdownAttributedBuilder` keeps
/// the open tags itself and only needs to be told what each piece says.
enum MarkdownHTML {
    struct Tag: Equatable {
        /// Lowercased.
        let name: String
        /// Names lowercased, values with their entities resolved.
        let attributes: [String: String]
    }

    enum Token: Equatable {
        case open(Tag)
        case close(String)
        /// Entities resolved, whitespace as written.
        case text(String)
    }

    private static let maxNameLength = 32
    private static let maxAttributes = 32
    private static let maxTagLength = 8 * 1024
    /// How many times something that starts like a tag may turn out not to
    /// be one before the rest is taken as text.
    private static let maxBrokenTags = 64

    /// Comments, doctypes and processing instructions are dropped, and so is
    /// everything inside `<script>` and `<style>`. A `<` that does not start
    /// a tag stays text.
    static func tokens(_ raw: String) -> [Token] {
        let bytes = Array(raw.utf8)
        var tokens: [Token] = []
        var index = 0
        var textStart = 0
        var brokenTags = 0

        func flushText(upTo end: Int) {
            guard end > textStart else { return }
            tokens.append(.text(decodingEntities(String(decoding: bytes[textStart..<end], as: UTF8.self))))
        }
        func skip(to end: Int, from start: Int) {
            flushText(upTo: start)
            index = end
            textStart = end
        }

        while index < bytes.count {
            guard bytes[index] == UInt8(ascii: "<") else { index += 1; continue }
            if starts(bytes, at: index, with: "<!--") {
                let close = find("-->", in: bytes, from: index + 4)
                skip(to: close.map { $0 + 3 } ?? bytes.count, from: index)
            } else if index + 1 < bytes.count,
                      bytes[index + 1] == UInt8(ascii: "!") || bytes[index + 1] == UInt8(ascii: "?") {
                let close = bytes[index...].firstIndex(of: UInt8(ascii: ">"))
                skip(to: close.map { $0 + 1 } ?? bytes.count, from: index)
            } else if brokenTags >= maxBrokenTags {
                break
            } else if let (token, end) = tag(in: bytes, at: index) {
                let start = index
                skip(to: end, from: start)
                if case .open(let tag) = token, tag.name == "script" || tag.name == "style" {
                    // Nothing in there is prose.
                    let close = find("</" + tag.name, in: bytes, from: end)
                    let after = close.flatMap { bytes[$0...].firstIndex(of: UInt8(ascii: ">")) }
                    skip(to: after.map { $0 + 1 } ?? bytes.count, from: end)
                    textStart = index
                } else {
                    tokens.append(token)
                }
            } else {
                index += 1
                if index < bytes.count, isLetter(bytes[index]) || bytes[index] == UInt8(ascii: "/") { brokenTags += 1 }
            }
        }
        flushText(upTo: bytes.count)
        return tokens
    }

    /// The tag starting at the `<` at `start`, and the index just past its
    /// `>`. `nil` when what follows is not a complete tag.
    private static func tag(in bytes: [UInt8], at start: Int) -> (Token, Int)? {
        // A tag is short. Without the bound, a page of `<a <a <a …` would be
        // read to its end once for every `<` in it.
        let limit = min(bytes.count, start + maxTagLength)
        var index = start + 1
        let isClosing = index < limit && bytes[index] == UInt8(ascii: "/")
        if isClosing { index += 1 }

        let nameStart = index
        guard index < limit, isLetter(bytes[index]) else { return nil }
        while index < limit, isNameByte(bytes[index]) { index += 1 }
        guard index - nameStart <= maxNameLength else { return nil }
        let name = String(decoding: bytes[nameStart..<index], as: UTF8.self).lowercased()

        if isClosing {
            guard let close = bytes[index..<limit].firstIndex(of: UInt8(ascii: ">")) else { return nil }
            return (.close(name), close + 1)
        }

        var attributes: [String: String] = [:]
        while true {
            while index < limit, isSpace(bytes[index]) || bytes[index] == UInt8(ascii: "/") { index += 1 }
            guard index < limit else { return nil }
            if bytes[index] == UInt8(ascii: ">") { return (.open(Tag(name: name, attributes: attributes)), index + 1) }

            let keyStart = index
            while index < limit, !isSpace(bytes[index]),
                  bytes[index] != UInt8(ascii: "="), bytes[index] != UInt8(ascii: ">"),
                  bytes[index] != UInt8(ascii: "/") { index += 1 }
            // A stray `=` with no name before it would otherwise never move.
            guard index > keyStart else { index += 1; continue }
            let key = String(decoding: bytes[keyStart..<index], as: UTF8.self).lowercased()

            var value = ""
            var lookahead = index
            while lookahead < limit, isSpace(bytes[lookahead]) { lookahead += 1 }
            if lookahead < limit, bytes[lookahead] == UInt8(ascii: "=") {
                index = lookahead + 1
                while index < limit, isSpace(bytes[index]) { index += 1 }
                guard index < limit else { return nil }
                let quote = bytes[index]
                if quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") {
                    guard let close = bytes[(index + 1)..<limit].firstIndex(of: quote) else { return nil }
                    value = String(decoding: bytes[(index + 1)..<close], as: UTF8.self)
                    index = close + 1
                } else {
                    let valueStart = index
                    while index < limit, !isSpace(bytes[index]), bytes[index] != UInt8(ascii: ">") { index += 1 }
                    value = String(decoding: bytes[valueStart..<index], as: UTF8.self)
                }
            }
            if attributes.count < maxAttributes, attributes[key] == nil {
                attributes[key] = decodingEntities(value)
            }
        }
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        (byte | 0x20) >= UInt8(ascii: "a") && (byte | 0x20) <= UInt8(ascii: "z")
    }

    private static func isNameByte(_ byte: UInt8) -> Bool {
        isLetter(byte) || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
            || byte == UInt8(ascii: "-") || byte == UInt8(ascii: ":")
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || (byte >= 0x09 && byte <= 0x0D)
    }

    private static func starts(_ bytes: [UInt8], at index: Int, with prefix: String) -> Bool {
        bytes[index...].starts(with: prefix.utf8)
    }

    /// Case-insensitive for ASCII letters, which is all `needle` ever holds.
    private static func find(_ needle: String, in bytes: [UInt8], from start: Int) -> Int? {
        let pattern = Array(needle.lowercased().utf8)
        guard !pattern.isEmpty, start <= bytes.count - pattern.count else { return nil }
        var index = start
        while index <= bytes.count - pattern.count {
            var matched = 0
            while matched < pattern.count {
                let byte = bytes[index + matched]
                guard (isLetter(byte) ? byte | 0x20 : byte) == pattern[matched] else { break }
                matched += 1
            }
            if matched == pattern.count { return index }
            index += 1
        }
        return nil
    }

    // MARK: Text

    /// `&amp;`, `&#8212;`, `&#x2014;` and HTML's named entities as the
    /// characters they stand for. Anything unrecognised stays as written.
    static func decodingEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        result.reserveCapacity(text.count)
        var rest = Substring(text)
        while let ampersand = rest.firstIndex(of: "&") {
            result += rest[..<ampersand]
            let tail = rest[rest.index(after: ampersand)...]
            if let semicolon = tail.prefix(maxNameLength).firstIndex(of: ";"),
               let character = entity(tail[..<semicolon]) {
                result.unicodeScalars.append(character)
                rest = tail[tail.index(after: semicolon)...]
            } else {
                result.append("&")
                rest = tail
            }
        }
        result += rest
        return result
    }

    private static func entity(_ name: Substring) -> Unicode.Scalar? {
        if name.hasPrefix("#") {
            let digits = name.dropFirst()
            let value = digits.first == "x" || digits.first == "X"
                ? UInt32(digits.dropFirst(), radix: 16)
                : UInt32(digits, radix: 10)
            // NUL would end the string for everything written in C below.
            return value.flatMap { $0 == 0 ? nil : Unicode.Scalar($0) }
        }
        guard !name.isEmpty, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        if name == "apos" { return "'" }
        // libxml2's table of the HTML 4 entities; a lookup in a constant array.
        let value = String(name).withCString { pointer in
            pointer.withMemoryRebound(to: xmlChar.self, capacity: name.utf8.count + 1) {
                htmlEntityLookup($0)?.pointee.value
            }
        }
        return value.flatMap { Unicode.Scalar($0) }
    }

    /// Runs of spaces and line breaks as the single space a browser shows.
    /// A no-break space is not one of them.
    static func collapsingWhitespace(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        var inSpace = false
        for scalar in text.unicodeScalars {
            if scalar == " " || (scalar.value >= 0x09 && scalar.value <= 0x0D) {
                inSpace = true
            } else {
                if inSpace { result.unicodeScalars.append(" ") }
                inSpace = false
                result.unicodeScalars.append(scalar)
            }
        }
        if inSpace { result.unicodeScalars.append(" ") }
        return result
    }

    // MARK: Attributes

    /// `align="center"`, `style="text-align: center"` or the `<center>` tag.
    static func alignment(of tag: Tag) -> NSTextAlignment? {
        if tag.name == "center" { return .center }
        var value = tag.attributes["align"]?.lowercased()
        if value == nil, let style = tag.attributes["style"]?.lowercased(),
           let property = style.range(of: "text-align") {
            value = style[property.upperBound...]
                .drop { $0 == ":" || $0 == " " }
                .prefix { $0.isLetter }
                .lowercased()
        }
        switch value?.trimmingCharacters(in: .whitespaces) {
        case "center", "middle": return .center
        case "right": return .right
        case "left": return .left
        case "justify": return .justified
        default: return nil
        }
    }

    /// `width="200"`, `"200px"` or `"50%"` of `whole`, in points.
    static func length(_ value: String?, of whole: CGFloat) -> CGFloat? {
        guard var text = value?.trimmingCharacters(in: .whitespaces).lowercased(), !text.isEmpty else { return nil }
        var scale: CGFloat = 1
        if text.hasSuffix("%") {
            text.removeLast()
            scale = whole / 100
        } else if text.hasSuffix("px") {
            text.removeLast(2)
        }
        guard let number = Double(text), number.isFinite, number > 0 else { return nil }
        return CGFloat(number) * scale
    }
}
