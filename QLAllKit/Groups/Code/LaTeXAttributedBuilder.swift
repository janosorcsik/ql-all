//
//  LaTeXAttributedBuilder.swift
//  QLAllKit
//
//  Interprets the deliberately narrow LaTeX subset described in docs/08 §9.6
//  and produces an NSAttributedString. Math spans ($...$, $$...$$, \[...\],
//  equation/align) are handed to SwaTex and inserted as image attachments;
//  everything else — sections, itemize, bold/italic/mono, links, size
//  switches, \hfill, escapes — is interpreted by hand, because no native
//  Swift/ObjC library renders a *whole* LaTeX document without a WebView.
//
//  Any failure inside a single math span falls back to that span's literal
//  source rendered in monospace — never a blank or broken view. Anything the
//  interpreter doesn't recognise degrades the same way real TeX degrades
//  gracefully in a lot of minimal renderers: `\foo{arg}` keeps `arg`, bare
//  `\foo` is dropped.
//

import AppKit
import Foundation
import SwaTex
import SwaTexRender

@MainActor
public enum LaTeXAttributedBuilder {
    public static func build(_ document: LaTeXDocument, theme: Theme) -> NSAttributedString {
        Parser(theme: theme).run(document.body)
    }
}

@MainActor
private final class Parser {
    private let theme: Theme
    private var chars: [Character] = []
    private var idx = 0

    private struct State {
        var bold = false
        var italic = false
        var mono = false
        var sizeScale: CGFloat = 1
        var isLink = false
    }
    private var state = State()

    private enum Environment {
        case itemize
        case center
        case other
    }
    private var environments: [Environment] = []
    private var alignmentStack: [NSTextAlignment] = []

    private var alignment: NSTextAlignment = .left
    private var indent: CGFloat = 0
    private var pendingSpacingBefore: CGFloat = 0
    private let output = NSMutableAttributedString()
    private var pending = NSMutableAttributedString()

    init(theme: Theme) { self.theme = theme }

    func run(_ source: String) -> NSAttributedString {
        chars = Array(source)
        idx = 0
        while idx < chars.count {
            if match("\\begin{") { handleBegin(); continue }
            if match("\\end{") { handleEnd(); continue }
            if match("\\section*{") || match("\\section{") { handleSection(); continue }
            if match("\\centerline{") { handleCenterline(); continue }
            if match("\\vspace{") { handleVspace(); continue }
            if matchWordCommand("item") { handleItem(); continue }
            if chars[idx] == "\n" {
                var newlines = 0
                while idx < chars.count, chars[idx] == "\n" || chars[idx] == " " || chars[idx] == "\t" {
                    if chars[idx] == "\n" { newlines += 1 }
                    idx += 1
                }
                if newlines >= 2 {
                    flushParagraph()
                } else if pending.length > 0, !pending.string.hasSuffix(" ") {
                    pending.append(NSAttributedString(string: " ", attributes: currentAttributes()))
                }
                continue
            }
            appendToken(into: pending)
        }
        flushParagraph()
        return output
    }

    // MARK: Structural commands

    private func handleBegin() {
        idx += "\\begin{".count
        let name = readUntil("}")
        switch name {
        case "itemize", "enumerate":
            flushParagraph()
            environments.append(.itemize)
            indent += 20
        case "center":
            flushParagraph()
            environments.append(.center)
            alignmentStack.append(alignment)
            alignment = .center
        case "tabular", "tabular*", "tabularx", "array", "longtable":
            // \begin{tabular}[t]{|l|r|} — and the starred/X variants take a
            // total-width argument before the position one.
            skipWhitespace()
            if name == "tabular*" || name == "tabularx" { _ = readBraceGroupRaw() }
            skipOptionalBracketArgument()
            let spec = readBraceGroupRaw()
            let body = readUntil("\\end{\(name)}")
            appendTabular(spec: spec, body: body)
        case "equation", "equation*", "align", "align*", "displaymath", "math":
            let raw = readUntil("\\end{\(name)}")
            flushParagraph()
            let saved = alignment
            alignment = .center
            appendMathAttachment(raw, display: true, into: pending)
            flushParagraph()
            alignment = saved
        default:
            environments.append(.other)
        }
    }

    private func handleEnd() {
        idx += "\\end{".count
        _ = readUntil("}")
        guard let top = environments.popLast() else { return }
        switch top {
        case .itemize:
            flushParagraph()
            indent = max(0, indent - 20)
        case .center:
            flushParagraph()
            alignment = alignmentStack.popLast() ?? .left
        case .other:
            break
        }
    }

    private func handleSection() {
        if match("\\section*{") {
            idx += "\\section*{".count
        } else {
            idx += "\\section{".count
        }
        flushParagraph()
        let saved = state
        state.bold = true
        state.sizeScale = 1.35
        let heading = readBraceGroupBody()
        state = saved
        pendingSpacingBefore = max(pendingSpacingBefore, 16)
        pending = heading
        flushParagraph()
        pending = NSMutableAttributedString(attachment: ruleAttachment())
        pendingSpacingBefore = 0
        flushParagraph(extraSpacingAfter: 6)
    }

    private func handleCenterline() {
        idx += "\\centerline{".count
        let inner = readBraceGroupBody()
        flushParagraph()
        let saved = alignment
        alignment = .center
        pending = inner
        flushParagraph()
        alignment = saved
    }

    private func handleVspace() {
        idx += "\\vspace{".count
        let raw = readUntil("}")
        let numeric = raw.filter { $0.isNumber || $0 == "." || $0 == "-" }
        let value = Double(numeric) ?? 0
        pendingSpacingBefore += CGFloat(max(0, value))
    }

    private func handleItem() {
        flushParagraph()
        pending.append(NSAttributedString(string: "\u{2022}  ", attributes: currentAttributes()))
    }

    // MARK: Token-level (works inside any buffer: top-level paragraph or a brace group)

    private func appendToken(into buffer: NSMutableAttributedString) {
        guard idx < chars.count else { return }
        let c = chars[idx]

        if c == "%" {
            while idx < chars.count, chars[idx] != "\n" { idx += 1 }
            return
        }

        if c == "\\" {
            let literals: Set<Character> = ["#", "%", "&", "_", "$", "{", "}", "~", "^"]
            if idx + 1 < chars.count, literals.contains(chars[idx + 1]) {
                buffer.append(NSAttributedString(string: String(chars[idx + 1]), attributes: currentAttributes()))
                idx += 2
                return
            }
            if idx + 1 < chars.count, chars[idx + 1] == "\\" {
                buffer.append(NSAttributedString(string: "\u{2028}", attributes: currentAttributes()))
                idx += 2
                return
            }
            // \[ ... \] is the other display-math delimiter pair (alongside
            // $$...$$ and the equation/align environments) — same raw,
            // uninterpreted scan-to-marker treatment, just a different marker.
            if idx + 1 < chars.count, chars[idx + 1] == "[" {
                idx += 2
                let raw = readUntil("\\]")
                appendMathAttachment(raw, display: true, into: buffer)
                return
            }
            idx += 1
            let name = readCommandName()
            dispatch(command: name, into: buffer)
            return
        }

        if c == "$" {
            idx += 1
            if idx < chars.count, chars[idx] == "$" {
                idx += 1
                let raw = readUntil("$$")
                appendMathAttachment(raw, display: true, into: buffer)
            } else {
                let raw = readUntilUnescapedDollar()
                appendMathAttachment(raw, display: false, into: buffer)
            }
            return
        }

        if c == "~" {
            buffer.append(NSAttributedString(string: "\u{00A0}", attributes: currentAttributes()))
            idx += 1
            return
        }

        if c == "{" {
            let inner = readBraceGroupBody()
            buffer.append(inner)
            return
        }

        if c == "}" {
            // Unbalanced/stray — defensively skip rather than loop forever.
            idx += 1
            return
        }

        // Plain run: everything up to the next character with special meaning.
        var run = ""
        while idx < chars.count {
            let ch = chars[idx]
            if ch == "\\" || ch == "$" || ch == "~" || ch == "{" || ch == "}" || ch == "%" { break }
            if ch.isWhitespace {
                if !run.hasSuffix(" ") { run.append(" ") }
            } else {
                run.append(ch)
            }
            idx += 1
        }
        if !run.isEmpty {
            buffer.append(NSAttributedString(string: run, attributes: currentAttributes()))
        }
    }

    private func dispatch(command name: String, into buffer: NSMutableAttributedString) {
        switch name {
        case "textbf":
            wrapBraceGroup(into: buffer) { $0.bold = true }
        case "textit", "emph":
            wrapBraceGroup(into: buffer) { $0.italic = true }
        case "texttt":
            wrapBraceGroup(into: buffer) { $0.mono = true }
        case "href":
            guard idx < chars.count, chars[idx] == "{" else { return }
            let url = readBraceGroupBody().string
            guard idx < chars.count, chars[idx] == "{" else { return }
            let saved = state
            state.isLink = true
            let text = readBraceGroupBody()
            state = saved
            applyLink(url, to: text)
            buffer.append(text)
        case "url":
            guard idx < chars.count, chars[idx] == "{" else { return }
            let saved = state
            state.isLink = true
            let text = readBraceGroupBody()
            state = saved
            applyLink(text.string, to: text)
            buffer.append(text)
        case "Huge": state.sizeScale = 2.0
        case "huge": state.sizeScale = 1.7
        case "LARGE": state.sizeScale = 1.45
        case "Large": state.sizeScale = 1.25
        case "large": state.sizeScale = 1.1
        case "normalsize": state.sizeScale = 1.0
        case "small": state.sizeScale = 0.9
        case "footnotesize": state.sizeScale = 0.82
        case "scriptsize": state.sizeScale = 0.75
        case "tiny": state.sizeScale = 0.68
        case "hfill":
            buffer.append(NSAttributedString(string: "\t", attributes: currentAttributes()))
        case "newline":
            buffer.append(NSAttributedString(string: "\u{2028}", attributes: currentAttributes()))
        case "needspace":
            if idx < chars.count, chars[idx] == "{" { _ = readBraceGroupBody() }
        default:
            // Unknown command: `\foo{arg}` keeps arg, bare `\foo` drops.
            if idx < chars.count, chars[idx] == "{" {
                let arg = readBraceGroupBody()
                buffer.append(arg)
            }
            if idx < chars.count, chars[idx] == " " { idx += 1 }
        }
    }

    private func wrapBraceGroup(into buffer: NSMutableAttributedString, mutate: (inout State) -> Void) {
        guard idx < chars.count, chars[idx] == "{" else { return }
        let saved = state
        mutate(&state)
        let inner = readBraceGroupBody()
        state = saved
        buffer.append(inner)
    }

    private func applyLink(_ urlString: String, to text: NSMutableAttributedString) {
        let range = NSRange(location: 0, length: text.length)
        text.addAttribute(.foregroundColor, value: theme.accent.nsColor, range: range)
        text.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
        if let url = URL(string: urlString) {
            text.addAttribute(.link, value: url, range: range)
        }
    }

    // MARK: Math

    private func appendMathAttachment(_ source: String, display: Bool, into buffer: NSMutableAttributedString) {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let color = SwaTex.Color(
            r: Float(theme.foreground.red), g: Float(theme.foreground.green),
            b: Float(theme.foreground.blue), a: Float(theme.foreground.alpha)
        )
        let style: MathStyle = display ? .display : .text
        if let cgImage = renderMath(trimmed, style: style, color: color) {
            let pointSize = CGSize(width: CGFloat(cgImage.width) / 2, height: CGFloat(cgImage.height) / 2)
            let image = NSImage(cgImage: cgImage, size: pointSize)
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = CGRect(origin: .zero, size: pointSize)
            buffer.append(NSAttributedString(attachment: attachment))
        } else {
            var attrs = currentAttributes()
            attrs[.font] = theme.nsFont(size: theme.monospaceSize)
            attrs[.foregroundColor] = theme.secondary.nsColor
            buffer.append(NSAttributedString(string: trimmed, attributes: attrs))
        }
    }

    private func renderMath(_ latex: String, style: MathStyle, color: SwaTex.Color) -> CGImage? {
        guard let result = try? ImageRenderer.image(
            latex: latex, style: style, color: color,
            options: RenderOptions(), displayScale: 2
        ) else { return nil }
        return result
    }

    // MARK: Scanning helpers

    private func match(_ literal: String) -> Bool {
        let needle = Array(literal)
        guard idx + needle.count <= chars.count else { return false }
        for offset in 0..<needle.count where chars[idx + offset] != needle[offset] { return false }
        return true
    }

    private func matchWordCommand(_ name: String) -> Bool {
        guard match("\\" + name) else { return false }
        let after = idx + name.count + 1
        if after < chars.count, chars[after].isLetter { return false }
        idx += name.count + 1
        return true
    }

    private func readCommandName() -> String {
        var name = ""
        while idx < chars.count, chars[idx].isLetter {
            name.append(chars[idx]); idx += 1
        }
        if idx < chars.count, chars[idx] == "*" { idx += 1 } // \section* etc, already consumed above for section itself
        return name
    }

    /// Reads from just after `idx` (which must be `"{"`) to the matching
    /// `"}"`, running the normal token interpreter over the contents so
    /// nested commands, math and escapes all still work, and returns the
    /// rendered result. Consumes the closing brace.
    private func readBraceGroupBody() -> NSMutableAttributedString {
        guard idx < chars.count, chars[idx] == "{" else { return NSMutableAttributedString() }
        idx += 1
        let buffer = NSMutableAttributedString()
        while idx < chars.count, chars[idx] != "}" {
            appendToken(into: buffer)
        }
        if idx < chars.count { idx += 1 } // consume "}"
        return buffer
    }

    /// Reads raw (uninterpreted) characters until `marker` is found, consumes
    /// the marker, and returns everything before it. Used for math spans and
    /// display environments, where the content is source for SwaTex, not
    /// something to interpret ourselves.
    private func readUntil(_ marker: String) -> String {
        let needle = Array(marker)
        var result = ""
        while idx < chars.count {
            if match(marker) { idx += needle.count; return result }
            result.append(chars[idx])
            idx += 1
        }
        return result
    }

    private func readUntilUnescapedDollar() -> String {
        var result = ""
        while idx < chars.count {
            if chars[idx] == "$" { idx += 1; return result }
            if chars[idx] == "\\", idx + 1 < chars.count, chars[idx + 1] == "$" {
                result.append("$")
                idx += 2
                continue
            }
            result.append(chars[idx])
            idx += 1
        }
        return result
    }


    private func skipWhitespace() {
        while idx < chars.count, chars[idx].isWhitespace { idx += 1 }
    }

    private func skipOptionalBracketArgument() {
        skipWhitespace()
        guard idx < chars.count, chars[idx] == "[" else { return }
        while idx < chars.count, chars[idx] != "]" { idx += 1 }
        if idx < chars.count { idx += 1 }
    }

    /// Reads a `{...}` group as raw, uninterpreted text, honouring nesting.
    private func readBraceGroupRaw() -> String {
        skipWhitespace()
        guard idx < chars.count, chars[idx] == "{" else { return "" }
        idx += 1
        var depth = 1
        var result = ""
        while idx < chars.count {
            let character = chars[idx]
            if character == "{" { depth += 1 }
            if character == "}" {
                depth -= 1
                if depth == 0 { idx += 1; return result }
            }
            result.append(character)
            idx += 1
        }
        return result
    }

    // MARK: Tables

    /// `tabular` / `array` / `longtable` as a fixed-pitch grid.
    ///
    /// AppKit does ship `NSTextTable`, but it is only reachable through the
    /// RTF importer — you cannot hand-build one and have TextKit honour it on
    /// a paragraph style. The Markdown group ran into the same wall and
    /// settled on a monospaced, column-aligned grid, so this matches it
    /// rather than inventing a second look for the same idea.
    private func appendTabular(spec: String, body: String) {
        let alignments = Self.columnAlignments(from: spec)
        var rows: [[NSAttributedString]] = []
        var rules: Set<Int> = []

        for raw in Self.splitRows(body) {
            var text = raw
            var sawRule = false
            while let stripped = Self.strippingLeadingRule(text) {
                text = stripped
                sawRule = true
            }
            if sawRule { rules.insert(rows.count) }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            rows.append(Self.splitCells(text).map { interpretCell($0) })
        }
        guard !rows.isEmpty else { return }

        let columnCount = rows.map(\.count).max() ?? 0
        guard columnCount > 0 else { return }
        let widths: [Int] = (0..<columnCount).map { column in
            rows.map { column < $0.count ? $0[column].string.count : 0 }.max() ?? 0
        }
        let gap = 2
        let totalWidth = widths.reduce(0, +) + gap * max(0, columnCount - 1)

        flushParagraph()
        let mono = theme.nsFont(size: 13)
        let plain: [NSAttributedString.Key: Any] = [
            .font: mono,
            .foregroundColor: theme.foreground.nsColor
        ]
        let faint: [NSAttributedString.Key: Any] = [
            .font: mono,
            .foregroundColor: theme.secondary.nsColor
        ]

        func rule() {
            pending.append(NSAttributedString(
                string: String(repeating: "\u{2500}", count: max(1, totalWidth)) + "\n",
                attributes: faint))
        }

        for (index, row) in rows.enumerated() {
            if rules.contains(index) { rule() }
            for column in 0..<columnCount {
                let cell = column < row.count ? row[column] : NSAttributedString()
                let padding = max(0, widths[column] - cell.string.count)
                let alignment = column < alignments.count ? alignments[column] : .left
                let leading: Int
                switch alignment {
                case .right: leading = padding
                case .center: leading = padding / 2
                default: leading = 0
                }
                if leading > 0 {
                    pending.append(NSAttributedString(
                        string: String(repeating: " ", count: leading), attributes: plain))
                }
                pending.append(cell)
                let trailing = padding - leading
                if trailing > 0 {
                    pending.append(NSAttributedString(
                        string: String(repeating: " ", count: trailing), attributes: plain))
                }
                if column < columnCount - 1 {
                    pending.append(NSAttributedString(
                        string: String(repeating: " ", count: gap), attributes: plain))
                }
            }
            pending.append(NSAttributedString(string: "\n", attributes: plain))
        }
        if rules.contains(rows.count) { rule() }
        flushParagraph(extraSpacingAfter: 8)
    }

    /// Runs the normal token interpreter over one cell's source, in monospace
    /// so the columns actually line up, and with every other bit of state
    /// (bold, italic, size, link) restored afterwards.
    private func interpretCell(_ source: String) -> NSAttributedString {
        let savedChars = chars
        let savedIndex = idx
        let savedState = state
        chars = Array(source.trimmingCharacters(in: .whitespacesAndNewlines))
        idx = 0
        state.mono = true
        let buffer = NSMutableAttributedString()
        while idx < chars.count { appendToken(into: buffer) }
        chars = savedChars
        idx = savedIndex
        state = savedState
        return buffer
    }

    /// `{|l|c|r|}` → `[.left, .center, .right]`. `p{5cm}`-style columns and
    /// every decoration (`|`, `@{...}`, `*{n}{...}`) are treated as left.
    private static func columnAlignments(from spec: String) -> [NSTextAlignment] {
        var result: [NSTextAlignment] = []
        var depth = 0
        for character in spec {
            switch character {
            case "{": depth += 1
            case "}": depth = max(0, depth - 1)
            case "l" where depth == 0: result.append(.left)
            case "c" where depth == 0: result.append(.center)
            case "r" where depth == 0: result.append(.right)
            case "p" where depth == 0: result.append(.left)
            case "m" where depth == 0: result.append(.left)
            case "b" where depth == 0: result.append(.left)
            case "X" where depth == 0: result.append(.left)
            default: break
            }
        }
        return result
    }

    /// Splits a tabular body on `\\` at brace depth zero, dropping the
    /// optional `[2pt]` spacing argument that may follow it.
    private static func splitRows(_ body: String) -> [String] {
        let characters = Array(body)
        var rows: [String] = []
        var current = ""
        var depth = 0
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "\\", index + 1 < characters.count, characters[index + 1] == "\\" {
                index += 2
                if index < characters.count, characters[index] == "[" {
                    while index < characters.count, characters[index] != "]" { index += 1 }
                    if index < characters.count { index += 1 }
                }
                rows.append(current)
                current = ""
                continue
            }
            if character == "\\", index + 1 < characters.count {
                current.append(character)
                current.append(characters[index + 1])
                index += 2
                continue
            }
            if character == "{" { depth += 1 }
            if character == "}" { depth = max(0, depth - 1) }
            current.append(character)
            index += 1
        }
        rows.append(current)
        return rows
    }

    /// Splits one row on `&` at brace depth zero. `\&` is a literal.
    private static func splitCells(_ row: String) -> [String] {
        let characters = Array(row)
        var cells: [String] = []
        var current = ""
        var depth = 0
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "\\", index + 1 < characters.count {
                current.append(character)
                current.append(characters[index + 1])
                index += 2
                continue
            }
            if character == "{" { depth += 1 }
            if character == "}" { depth = max(0, depth - 1) }
            if character == "&", depth == 0 {
                cells.append(current)
                current = ""
                index += 1
                continue
            }
            current.append(character)
            index += 1
        }
        cells.append(current)
        return cells
    }

    /// Removes one leading horizontal-rule command, or returns nil when the
    /// row does not start with one.
    private static func strippingLeadingRule(_ row: String) -> String? {
        let trimmed = row.drop(while: { $0.isWhitespace })
        for rule in ["\\hline", "\\toprule", "\\midrule", "\\bottomrule"] where trimmed.hasPrefix(rule) {
            return String(trimmed.dropFirst(rule.count))
        }
        guard trimmed.hasPrefix("\\cline") else { return nil }
        var rest = trimmed.dropFirst("\\cline".count).drop(while: { $0.isWhitespace })
        guard rest.hasPrefix("{") else { return String(rest) }
        rest = rest.dropFirst()
        while let first = rest.first, first != "}" { rest = rest.dropFirst() }
        if rest.first == "}" { rest = rest.dropFirst() }
        return String(rest)
    }

    // MARK: Attributes / fonts

    private func currentAttributes() -> [NSAttributedString.Key: Any] {
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font(for: state),
            .foregroundColor: theme.foreground.nsColor
        ]
        if state.isLink {
            attrs[.foregroundColor] = theme.accent.nsColor
        }
        return attrs
    }

    private func font(for state: State) -> NSFont {
        let size = max(6, 15 * state.sizeScale)
        var font = state.mono
            ? theme.nsFont(size: size)
            : NSFont.systemFont(ofSize: size, weight: state.bold ? .bold : .regular)
        if state.mono, state.bold {
            font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        }
        if state.italic {
            font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        }
        return font
    }

    // MARK: Paragraph flushing

    private func flushParagraph(extraSpacingAfter: CGFloat = 0) {
        guard !pending.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            pending = NSMutableAttributedString()
            return
        }
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.headIndent = indent
        style.firstLineHeadIndent = indent
        style.paragraphSpacingBefore = pendingSpacingBefore
        style.paragraphSpacing = extraSpacingAfter
        style.lineHeightMultiple = theme.lineHeightMultiple
        style.tabStops = [NSTextTab(textAlignment: .right, location: 620, options: [:])]
        style.defaultTabInterval = 620
        pending.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: pending.length))
        output.append(pending)
        output.append(NSAttributedString(string: "\n"))
        pending = NSMutableAttributedString()
        pendingSpacingBefore = 0
    }

    private func ruleAttachment() -> NSTextAttachment {
        let width: CGFloat = 620
        let height: CGFloat = 1
        let colour = theme.secondary.nsColor.withAlphaComponent(0.6)
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            colour.setFill()
            rect.fill()
            return true
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(x: 0, y: -2, width: width, height: height)
        return attachment
    }
}
