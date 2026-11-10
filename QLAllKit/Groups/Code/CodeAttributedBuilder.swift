//
//  CodeAttributedBuilder.swift
//  QLAllKit
//
//  Turns a CodeDocument into an attributed string: paint the whole body in the
//  default colour once, then overlay the token spans. Two passes over the text
//  storage, no per-character work.
//
//  Tokenising is split out into `CodeHighlight` so the renderer can run it off
//  the main thread alongside the file read; only the AppKit half stays here.
//

import AppKit
import Foundation

/// The tokeniser's output for one document: pure data, computed wherever is
/// convenient and applied on the main thread by `CodeAttributedBuilder`.
public enum CodeHighlight: Sendable {
    case tokens([Token])
    case log([LogHighlighter.Span])
    case none

    public static func compute(_ document: CodeDocument) -> CodeHighlight {
        switch document.mode {
        case .language(let spec): return .tokens(SyntaxHighlighter.tokenize(document.text, spec: spec))
        case .log: return .log(LogHighlighter.highlight(document.text))
        case .plain: return .none
        }
    }
}

@MainActor
public enum CodeAttributedBuilder {

    static func build(_ document: CodeDocument, highlight: CodeHighlight,
                      theme: Theme) -> NSAttributedString {
        // Same size, leading and ink as a fenced block in the Markdown preview.
        let font = theme.nsFont(size: 14)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = 1.45
        paragraph.lineBreakMode = document.isPlainProse ? .byWordWrapping
            : document.wrapsLongLines ? .byCharWrapping : .byClipping
        // Tabs every four characters. Without explicit stops AppKit uses its
        // 28-point default, which puts tab-indented code at the wrong depth.
        let advance = font.maximumAdvancement.width
        paragraph.defaultTabInterval = advance * 4
        paragraph.tabStops = []

        let result = NSMutableAttributedString(
            string: document.text,
            attributes: [
                .font: font,
                .foregroundColor: Prose.preCode,
                .paragraphStyle: paragraph,
                .ligature: 0
            ]
        )

        switch highlight {
        case .tokens(let tokens): apply(tokens, to: result, palette: .adaptive)
        case .log(let spans): applyLog(spans, to: result)
        case .none: break
        }

        return result
    }

    private static func apply(_ tokens: [Token],
                              to string: NSMutableAttributedString,
                              palette: CodePalette) {
        let length = string.length
        for token in tokens {
            guard let color = palette.color(for: token.kind) else { continue }
            let range = NSRange(location: token.location, length: token.length)
            guard NSMaxRange(range) <= length else { continue }
            string.addAttribute(.foregroundColor, value: color, range: range)
        }
    }

    private static func applyLog(_ spans: [LogHighlighter.Span],
                                 to string: NSMutableAttributedString) {
        let length = string.length
        guard let base = string.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        else { return }
        let bold = NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask)

        for span in spans {
            let range = NSRange(location: span.location, length: span.length)
            guard NSMaxRange(range) <= length else { continue }

            if let level = span.level {
                let color: NSColor
                switch level {
                case .fatal: color = CodePalette.fatal
                case .error: color = CodePalette.error
                case .warning: color = CodePalette.warning
                case .info: color = CodePalette.info
                case .debug: color = CodePalette.debug
                case .trace: color = CodePalette.trace
                }
                string.addAttribute(.foregroundColor, value: color, range: range)
                // Only the level that means "the process is gone" gets weight.
                if level == .fatal {
                    string.addAttribute(.font, value: bold, range: range)
                }
                continue
            }

            // Every span without a level is a timestamp — the only other rule.
            string.addAttribute(.foregroundColor, value: CodePalette.timestamp, range: range)
        }
    }
}
