import Foundation

/// Reads the inline styling out of one cue's text and removes the markup.
///
/// SubRip and WebVTT carry HTML-like tags (`<i>`, `<b>`, `<font color=…>`),
/// SubStation Alpha carries override blocks (`{\i1}`, `{\an8}`) and `\N` line
/// breaks. The parsing library hands all of it back as written, and a row
/// that reads `<i>Hello</i>` is noise. Italic, bold and underline are kept as
/// style runs; everything else - colours, positions, fonts, karaoke timing -
/// is dropped, because it describes the picture, not the line.
enum SubtitleMarkup {

    private enum Dialect {
        /// `<i>…</i>`, plus the `{\an8}` blocks players also honour in SubRip.
        case tags
        /// `{\i1}…{\i0}` and `\N`.
        case overrides
    }

    /// A tag longer than this is not a tag, it is a `<` in the dialogue.
    private static let maxTagLength = 256

    private static func dialect(for format: String) -> Dialect? {
        switch format {
        case "srt", "vtt", "sbv": return .tags
        case "ass", "ssa": return .overrides
        default: return nil
        }
    }

    /// The cue as one row of plain text - lines joined the way
    /// `SubtitleDocument.flatten` joins them - and where its styles apply.
    static func styled(_ raw: String, format: String) -> (text: String, styles: [SubtitleDocument.Style]) {
        guard let dialect = dialect(for: format),
              raw.utf8.contains(where: { $0 == UInt8(ascii: "<") || $0 == UInt8(ascii: "{") || $0 == UInt8(ascii: "\\") })
        else { return (SubtitleDocument.flatten(raw), []) }

        let characters = Array(raw.prefix(SubtitleDocument.textLimit))
        var lines: [[Piece]] = [[]]
        var state = State()
        var index = 0

        while index < characters.count {
            let character = characters[index]
            if character == "{", let close = closing("}", after: index, in: characters) {
                let body = characters[(index + 1)..<close]
                if dialect == .overrides {
                    state.apply(overrides: body)
                    index = close + 1
                    continue
                }
                if body.first == "\\" {
                    index = close + 1
                    continue
                }
            }
            if dialect == .tags, character == "<", let close = closing(">", after: index, in: characters),
               state.apply(tag: characters[(index + 1)..<close]) {
                index = close + 1
                continue
            }
            if dialect == .overrides, character == "\\", index + 1 < characters.count {
                switch characters[index + 1] {
                case "N":
                    lines.append([])
                    index += 2
                    continue
                case "n", "h":
                    lines[lines.count - 1].append(Piece(character: " ", traits: state.traits))
                    index += 2
                    continue
                default:
                    break
                }
            }
            if character.isNewline {
                lines.append([])
            } else {
                lines[lines.count - 1].append(Piece(character: character, traits: state.traits))
            }
            index += 1
        }
        return join(lines)
    }

    // MARK: Parsing

    private struct Piece {
        let character: Character
        let traits: SubtitleDocument.Style.Traits
    }

    private struct State {
        /// Tags nest, so each trait counts how many are open.
        private var italic = 0
        private var bold = 0
        private var underline = 0

        var traits: SubtitleDocument.Style.Traits {
            var traits: SubtitleDocument.Style.Traits = []
            if italic > 0 { traits.insert(.italic) }
            if bold > 0 { traits.insert(.bold) }
            if underline > 0 { traits.insert(.underline) }
            return traits
        }

        /// `false` when the text between the angle brackets is not a tag any
        /// of these formats define, and the `<` is dialogue.
        mutating func apply(tag body: ArraySlice<Character>) -> Bool {
            var body = body
            let isClosing = body.first == "/"
            if isClosing { body = body.dropFirst() }
            // WebVTT karaoke: `<00:00:01.500>`.
            if !isClosing, body.contains(":"), body.allSatisfy({ $0.isASCIIDigit || $0 == ":" || $0 == "." }) {
                return true
            }

            let name = String(body.prefix { $0.isLetter }).lowercased()
            let rest = body.dropFirst(name.count)
            guard !name.isEmpty, rest.first.map({ $0 == " " || $0 == "." || $0 == "/" || $0 == "\t" }) ?? true
            else { return false }

            let step = isClosing ? -1 : 1
            switch name {
            case "i", "em": italic = max(0, italic + step)
            case "b", "strong": bold = max(0, bold + step)
            case "u": underline = max(0, underline + step)
            case "font", "c", "v", "lang", "ruby", "rt", "s", "span": break
            default: return false
            }
            return true
        }

        /// The inside of one `{…}` block: tags run together, each led by a
        /// backslash. `\b` also takes a font weight, and `\r` resets the line
        /// to its style.
        mutating func apply(overrides body: ArraySlice<Character>) {
            for tag in body.split(separator: "\\") {
                let tag = String(tag).trimmingCharacters(in: .whitespaces)
                guard let first = tag.first else { continue }
                let argument = tag.dropFirst()
                guard argument.allSatisfy(\.isASCIIDigit) || first == "r" else { continue }
                let value = Int(argument) ?? 0
                switch first {
                case "i": italic = value == 1 ? 1 : 0
                case "b": bold = value == 1 || value >= 600 ? 1 : 0
                case "u": underline = value == 1 ? 1 : 0
                case "r": (italic, bold, underline) = (0, 0, 0)
                default: break
                }
            }
        }
    }

    private static func closing(_ mark: Character, after start: Int, in characters: [Character]) -> Int? {
        let end = min(characters.count, start + 1 + maxTagLength)
        for index in (start + 1)..<end {
            let character = characters[index]
            if character == mark { return index }
            if character.isNewline { return nil }
        }
        return nil
    }

    // MARK: Joining

    private static func join(_ lines: [[Piece]]) -> (text: String, styles: [SubtitleDocument.Style]) {
        var text = ""
        var styles: [SubtitleDocument.Style] = []
        var length = 0
        var run: (start: Int, traits: SubtitleDocument.Style.Traits)?

        func close() {
            if let open = run, !open.traits.isEmpty, open.start < length {
                styles.append(SubtitleDocument.Style(range: open.start..<length, traits: open.traits))
            }
            run = nil
        }

        for line in lines {
            guard let first = line.firstIndex(where: { !$0.character.isWhitespace }),
                  let last = line.lastIndex(where: { !$0.character.isWhitespace })
            else { continue }
            if !text.isEmpty {
                close()
                text += SubtitleDocument.lineSeparator
                length += SubtitleDocument.lineSeparator.utf16.count
            }
            for piece in line[first...last] {
                if run?.traits != piece.traits {
                    close()
                    run = (length, piece.traits)
                }
                text.append(piece.character)
                length += piece.character.utf16.count
            }
        }
        close()
        return (text, styles)
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
