import AppKit
import MermaidRender
import Foundation
import Markdown
import UniformTypeIdentifiers

/// Turns a swift-markdown tree into an `NSAttributedString` for TextKit.
///
/// No WebKit anywhere. That is the whole point of this project: a `WKWebView`
/// cannot be snapshotted inside a thumbnail extension, and even for previews it
/// drags a browser engine into a sandboxed XPC service that has a few hundred
/// milliseconds to live. Everything here is AppKit text attributes.
///
/// The tree is walked recursively rather than through `MarkupWalker`, because
/// the walker's `mutating` visit methods make it awkward to thread an inline
/// style stack through nested emphasis, and recursion reads better.
///
/// Not main-actor isolated: the preview builds the whole document off the
/// main thread and hands the string over (`buildOffMain`). What is made here
/// are model objects — strings, fonts, colours, paragraph styles, attachments
/// around an already decoded image. Text is measured (tables) but never laid
/// out in a view, and the one thing that needs the main thread, the panel's
/// appearance for Mermaid diagrams, comes in already resolved.
public enum MarkdownAttributedBuilder {
    public static func build(_ document: Document, theme: Theme, baseURL: URL?) -> NSAttributedString {
        build(document, theme: theme, baseURL: baseURL, diagrams: nil)
    }

    /// `diagrams` is the Mermaid theme from `diagramTheme(for:)`; without one
    /// a Mermaid block stays source.
    static func build(_ document: Document, theme: Theme, baseURL: URL?,
                      diagrams: DiagramTheme?) -> NSAttributedString {
        let context = Context(theme: theme, baseURL: baseURL, diagrams: diagrams)
        let output = NSMutableAttributedString()
        for child in document.children {
            context.appendBlock(child, to: output, indent: 0)
        }
        context.trimTrailingNewlines(output)
        makeRoomForChips(in: output)
        return output
    }

    /// A chip is wider than its text by its padding on either side. The text
    /// around it moves out of the way by the same amount, so the chip's edge
    /// lands where the code itself would have, a word space from its
    /// neighbours.
    private static func makeRoomForChips(in output: NSMutableAttributedString) {
        let string = output.string as NSString
        var runs: [NSRange] = []
        output.enumerateAttribute(.qlInlineChip, in: NSRange(location: 0, length: output.length)) { value, range, _ in
            if value != nil, range.length > 0 { runs.append(range) }
        }
        for run in runs {
            guard let font = output.attribute(.font, at: run.location, effectiveRange: nil) as? NSFont else { continue }
            let padding = BlockBackgroundLayoutManager.chipPadding(for: font)
            output.addAttribute(.kern, value: padding, range: NSRange(location: NSMaxRange(run) - 1, length: 1))
            guard run.location > 0 else { continue }
            // Nothing to push on at the start of a line, and a tab ends at its
            // stop whatever follows it.
            let before = string.character(at: run.location - 1)
            if before != 0x0A, before != 0x2028, before != 0x09 {
                output.addAttribute(.kern, value: padding, range: NSRange(location: run.location - 1, length: 1))
            }
        }
    }

    // MARK: Context

    /// Schemes a click on a link may leave the preview through. Anything
    /// else in a document — `x-apple.systempreferences:`, `ssh:`, a custom
    /// app scheme — stays text.
    static let webSchemes: Set<String> = ["http", "https", "mailto"]

    /// How far above the document's own folder an image or a linked file
    /// may live (`../assets/logo.png`, `../../images/x.png`), and the
    /// shallowest folder that climb may reach: `/Users/name/Projects`,
    /// never the home folder, a volume's root or anything above them.
    private static let fileRootClimb = 2
    private static let fileRootMinimumDepth = 3

    /// The folder local images and file links are confined to: the
    /// document's own, widened by up to `fileRootClimb` parents so that
    /// `../assets/logo.png` in `docs/guide.md` still shows.
    ///
    /// The sandbox exception that makes relative images readable at all
    /// covers every user's files and every volume; this is what keeps a
    /// document from reaching for more of that than its own project.
    static func fileRoot(for document: URL?) -> String? {
        guard let document, document.isFileURL else { return nil }
        var root = document.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent()
        for _ in 0..<fileRootClimb {
            let parent = root.deletingLastPathComponent()
            // `pathComponents` counts the leading "/" too.
            guard parent.pathComponents.count > fileRootMinimumDepth, parent.path != root.path else { break }
            root = parent
        }
        return root.path.hasSuffix("/") ? root.path : root.path + "/"
    }

    /// Carries the theme and the running list state through the recursion.
    private final class Context {
        let theme: Theme
        let baseURL: URL?
        let diagrams: DiagramTheme?
        /// Directory, with a trailing slash, that local images and file
        /// links must lie inside. See `fileRoot(for:)`.
        let fileRoot: String?

        /// Body text size. Headings and code derive from it.
        let bodySize: CGFloat = 16
        /// The one gap between blocks. Spacing adds up (after + before), so every
        /// block sets only `paragraphSpacing` to this and leaves `Before` at 0;
        /// the exceptions are headings (extra room above) and code bands.
        var blockGap: CGFloat { 20 }

        /// CSS `h2 + *`, `hr + *`: no top margin right after those blocks.
        private var suppressTop = false
        private var pendingSuppress = false

        /// CSS-style margin collapsing: the space still owed above a block
        /// after the previous block's own bottom spacing.
        func collapsedBefore(_ margin: CGFloat, _ output: NSAttributedString) -> CGFloat {
            guard output.length > 0, !suppressTop,
                  let prev = output.attribute(.paragraphStyle, at: lastParagraph(of: output).location,
                                              effectiveRange: nil) as? NSParagraphStyle
            else { return 0 }
            return max(0, margin - prev.paragraphSpacing)
        }

        /// The last paragraph in `output`. Its style is read at its first
        /// character: the newline that ends a paragraph is appended bare, and
        /// TextKit takes a paragraph's style from where it starts.
        private func lastParagraph(of output: NSAttributedString) -> NSRange {
            (output.string as NSString).paragraphRange(for: NSRange(location: output.length - 1, length: 0))
        }

        /// Recursion guard. `MarkdownDocument` never parses a tree deeper
        /// than this (cmark itself only caps lists), so for the preview it is
        /// a backstop; for any other caller it is what keeps a hostile
        /// document from blowing the stack of a sandboxed extension. Past
        /// the limit the subtree is dropped.
        ///
        /// A count alone is not enough off the main thread: one level here is
        /// several frames, a few kilobytes of stack each in a debug build,
        /// and a background thread has 512 KB in all. So the recursion also
        /// stops while this much stack is still left for whatever a leaf
        /// then calls — text measuring, image decoding, a diagram.
        private var depth = 0
        private static let maxDepth = MarkdownDocument.maxNestingDepth
        private static let minimumStackHeadroom = 128 * 1024

        /// Bytes of stack left on the current thread, or `Int.max` when the
        /// thread's bounds make no sense of where this frame is.
        private static func stackHeadroom() -> Int {
            let thread = pthread_self()
            // The stack grows down from its address.
            let top = UInt(bitPattern: pthread_get_stackaddr_np(thread))
            let size = UInt(pthread_get_stacksize_np(thread))
            var marker = 0
            let here = withUnsafePointer(to: &marker) { UInt(bitPattern: $0) }
            guard size <= top, here <= top, here >= top - size else { return .max }
            return Int(here - (top - size))
        }

        /// Local images shown per document, the size of one file and of all
        /// of them, and the pixels they may hold once decoded (about 4 bytes
        /// each). A README with a hundred screenshots fits; past any of
        /// these an image is its `🖼 name` placeholder.
        private static let maxImages = 100
        private static let maxImageBytes = 32 * 1024 * 1024
        private static let maxImageBytesTotal = 128 * 1024 * 1024
        private static let maxImagePixelsTotal = 128_000_000
        private var imageCount = 0
        private var imageBytes = 0
        private var imagePixels = 0
        /// Decoded images by path, so one used ten times is read once.
        private var images: [String: EPUBImages.Decoded?] = [:]

        /// Mermaid render budget per document. Each diagram is laid out and
        /// rasterised synchronously while the attributed string is built, so
        /// a README with dozens of big flowcharts could hold the preview panel
        /// for seconds. After the budget is spent further blocks fall through
        /// to the plain highlighted code path.
        private var mermaidClock = ContinuousClock()
        private var mermaidSpent: Duration = .zero
        private static let mermaidBudget: Duration = .milliseconds(1500)
        private static let mermaidMaxSourceBytes = 16 * 1024

        /// HTML elements a block opened and no block has closed yet, outermost
        /// first. See `appendHTML`.
        private var htmlScopes: [HTMLScope] = []

        /// Markdown lists being written, and with the HTML ones how deep an
        /// item sits: a list inside a quote or a `<details>` is still a
        /// first list and gets the solid bullet.
        private var listDepth = 0
        private var listNesting: Int {
            listDepth + htmlScopes.count { $0.kind.isList }
        }

        init(theme: Theme, baseURL: URL?, diagrams: DiagramTheme?) {
            self.theme = theme
            self.baseURL = baseURL
            self.diagrams = diagrams
            self.fileRoot = MarkdownAttributedBuilder.fileRoot(for: baseURL)
        }

        /// Runs `body` one level deeper, or skips it once the tree is
        /// implausibly deep.
        private func nested<T>(_ fallback: T, _ body: () -> T) -> T {
            guard depth < Self.maxDepth, Self.stackHeadroom() > Self.minimumStackHeadroom else {
                return fallback
            }
            depth += 1
            defer { depth -= 1 }
            return body()
        }

        // MARK: Blocks

        func appendBlock(_ markup: Markup, to output: NSMutableAttributedString, indent: Int) {
            nested(()) { appendBlockUnguarded(markup, to: output, indent: indent) }
        }

        private func appendBlockUnguarded(_ markup: Markup, to output: NSMutableAttributedString,
                                          indent outer: Int) {
            suppressTop = pendingSuppress
            pendingSuppress = false
            dropStaleScopes()
            if let html = markup as? HTMLBlock {
                appendHTML(html.rawHTML, to: output, indent: outer)
                return
            }
            let indent = outer + htmlIndent
            switch markup {
            case let heading as Heading:
                append(heading: heading, to: output, indent: indent)
            case let paragraph as Paragraph:
                appendParagraph(inline(of: paragraph, style: .body(bodySize)),
                                to: output, indent: indent, spacing: blockGap)
            case let code as CodeBlock:
                append(code: code, to: output, indent: indent)
            case let quote as BlockQuote:
                append(quote: quote, to: output, indent: indent)
            case let list as UnorderedList:
                append(list: list, to: output, indent: indent, ordered: false, start: 1)
            case let list as OrderedList:
                append(list: list, to: output, indent: indent,
                       ordered: true, start: Int(list.startIndex))
            case let table as Markdown.Table:
                append(table: table, to: output, indent: indent)
            case is ThematicBreak:
                appendRule(to: output, indent: indent)
            case let directive as BlockDirective:
                for child in directive.children { appendBlock(child, to: output, indent: indent) }
            default:
                for child in markup.children { appendBlock(child, to: output, indent: indent) }
            }
        }

        private func append(heading: Heading, to output: NSMutableAttributedString, indent: Int) {
            let level = max(1, min(6, heading.level))
            appendHeading(inline(of: heading, style: headingStyle(level)),
                          level: level, to: output, indent: indent)
        }

        /// `level` is 1...6.
        private func headingStyle(_ level: Int) -> InlineStyle {
            let sizes: [CGFloat] = [36, 24, 20, 16, 16, 16]
            let weight: NSFont.Weight = level == 1 ? .heavy : (level == 2 ? .bold : (level <= 4 ? .semibold : .regular))
            return InlineStyle(size: sizes[level - 1], weight: weight, color: Prose.headings)
        }

        private func appendHeading(_ text: NSMutableAttributedString, level: Int,
                                   to output: NSMutableAttributedString, indent: Int) {
            let tops: [CGFloat] = [0, 48, 32, 24, 0, 0]
            let bottoms: [CGFloat] = [32, 24, 12, 8, 0, 0]
            let heights: [CGFloat] = [0.93, 1.12, 1.34, 1.26, 1.47, 1.47]

            let paragraph = baseParagraph(indent: indent)
            paragraph.paragraphSpacingBefore = collapsedBefore(tops[level - 1], output)
            paragraph.paragraphSpacing = bottoms[level - 1]
            paragraph.lineHeightMultiple = heights[level - 1]
            if level >= 2 && level <= 4 { pendingSuppress = true }
            text.addAttribute(.paragraphStyle, value: paragraph,
                              range: NSRange(location: 0, length: text.length))
            output.append(text)
            output.append(newline())
        }

        private func appendParagraph(_ text: NSMutableAttributedString,
                                     to output: NSMutableAttributedString,
                                     indent: Int,
                                     spacing: CGFloat,
                                     hanging: CGFloat = 0) {
            guard text.length > 0 else { return }
            let paragraph = baseParagraph(indent: indent)
            paragraph.headIndent += hanging
            if hanging > 0 {
                paragraph.tabStops = [NSTextTab(textAlignment: .left,
                                                location: paragraph.headIndent)]
                paragraph.defaultTabInterval = 0
            }
            paragraph.paragraphSpacing = spacing
            // The multiple scales the whole line, so an image in it would get
            // a gap above as tall as a third of the image.
            var hasAttachment = false
            text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, stop in
                if value != nil { hasAttachment = true; stop.pointee = true }
            }
            if hasAttachment {
                paragraph.lineHeightMultiple = 1
                if spacing == blockGap {
                    paragraph.paragraphSpacingBefore = collapsedBefore(32, output)
                    paragraph.paragraphSpacing = 32
                }
            }
            text.addAttribute(.paragraphStyle, value: paragraph,
                              range: NSRange(location: 0, length: text.length))
            output.append(text)
            output.append(newline())
        }

        private func append(code: CodeBlock, to output: NSMutableAttributedString, indent: Int) {
            append(codeText: code.code.trimmingCharacters(in: .newlines),
                   language: code.language, to: output, indent: indent)
        }

        /// A fenced block: monospaced, tinted background, optional language tag,
        /// and — when the info string names a language we know — the same
        /// syntax colours the Code group uses (docs/06 §5.3).
        private func append(codeText: String, language: String?,
                            to output: NSMutableAttributedString, indent: Int) {
            guard !codeText.isEmpty else { return }

            // Mermaid (docs/08 §9.10): a fenced ```mermaid``` or ```mmd``` block
            // renders as a diagram image instead of coloured source. Any error —
            // an unsupported diagram type, a syntax mistake, whatever — falls
            // straight through to the normal syntax-highlighted block below, so
            // a bad diagram never means a blank preview.
            if let language, ["mermaid", "mmd"].contains(language.lowercased()),
               let attachment = mermaidAttachment(for: codeText) {
                let paragraph = baseParagraph(indent: indent)
                paragraph.paragraphSpacing = blockGap
                paragraph.alignment = .center
                let run = NSMutableAttributedString(attachment: attachment)
                run.addAttribute(.paragraphStyle, value: paragraph,
                                  range: NSRange(location: 0, length: run.length))
                output.append(run)
                output.append(newline())
                return
            }

            // One id per block, so two blocks in a row are not merged into a
            // single band by the layout manager.
            let blockID = output.length
            let hasTag = language?.isEmpty == false
            if let language, !language.isEmpty {
                let tag = NSMutableAttributedString(string: language.lowercased() + "\n")
                let tagParagraph = baseParagraph(indent: indent, aligned: false)
                tagParagraph.paragraphSpacingBefore = Self.bandPadding + collapsedBefore(24, output)
                tagParagraph.firstLineHeadIndent += 16
                tagParagraph.headIndent += 16
                tag.addAttributes([
                    .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .medium),
                    .foregroundColor: theme.secondary.nsColor,
                    .backgroundColor: codeBackground,
                    .qlBlockBackground: blockID,
                    .paragraphStyle: tagParagraph,
                ], range: NSRange(location: 0, length: tag.length))
                output.append(tag)
            }

            let block = NSMutableAttributedString(string: codeText + "\n")
            let paragraph = baseParagraph(indent: indent, aligned: false)
            paragraph.firstLineHeadIndent += 16
            paragraph.headIndent += 16
            // No paragraphSpacing here: every newline inside the block ends a
            // paragraph, so spacing would open a gap under every single line
            // (the block looked double-spaced). The gap below the block goes
            // on the last paragraph only, further down.
            paragraph.lineHeightMultiple = 1.45
            paragraph.lineBreakMode = .byCharWrapping
            block.addAttributes([
                .font: monospace(size: 14),
                .foregroundColor: Prose.preCode,
                .backgroundColor: codeBackground,
                // Paints edge to edge instead of hugging the glyphs, so the head
                // indent and the tail of every short line are tinted too. See
                // `BlockBackgroundLayoutManager`.
                .qlBlockBackground: blockID,
                .paragraphStyle: paragraph,
            ], range: NSRange(location: 0, length: block.length))

            let ns = block.string as NSString
            let lastLine = ns.lineRange(for: NSRange(location: max(0, ns.length - 1), length: 0))
            if !hasTag,
               let first = paragraph.mutableCopy() as? NSMutableParagraphStyle {
                first.paragraphSpacingBefore = Self.bandPadding + collapsedBefore(24, output)
                block.addAttribute(.paragraphStyle, value: first,
                                   range: ns.lineRange(for: NSRange(location: 0, length: 0)))
            }
            if let last = (block.attribute(.paragraphStyle, at: lastLine.location,
                                           effectiveRange: nil) as? NSParagraphStyle)?
                .mutableCopy() as? NSMutableParagraphStyle {
                last.paragraphSpacing = 24 + Self.bandPadding
                block.addAttribute(.paragraphStyle, value: last, range: lastLine)
            }
            applyHangingIndent(to: block, base: paragraph.firstLineHeadIndent,
                               colours: tokenColours(codeText, language: language, limit: block.length))
            output.append(block)
        }

        /// Wrapped lines of a code block continue under the indentation of
        /// their first line, instead of snapping back to the left edge.
        ///
        /// The token colours go on in the same pass, line by line. Every
        /// attribute change splits a run, and the runs after it are moved up
        /// to make room: colouring the whole block first and styling its
        /// lines afterwards moved every colour run once per line, which took
        /// 23 s for a 100,000-line block. Working from the top down there is
        /// never more than the unstyled rest behind the edit.
        private func applyHangingIndent(to block: NSMutableAttributedString, base: CGFloat,
                                        colours: [(range: NSRange, colour: NSColor)]) {
            let font = monospace(size: bodySize - 2)
            let charWidth = font.maximumAdvancement.width
            let ns = block.string as NSString
            var location = 0
            var next = 0
            while location < ns.length {
                let line = ns.lineRange(for: NSRange(location: location, length: 0))
                var spaces = 0
                var index = line.location
                while index < NSMaxRange(line) {
                    let unit = ns.character(at: index)
                    if unit == 0x20 { spaces += 1 } else if unit == 0x09 { spaces += 4 } else { break }
                    index += 1
                }
                if spaces > 0,
                   let style = block.attribute(.paragraphStyle, at: line.location,
                                               effectiveRange: nil) as? NSParagraphStyle,
                   let mutable = style.mutableCopy() as? NSMutableParagraphStyle {
                    let hang = min(CGFloat(spaces) * charWidth, Self.tableWidth / 2)
                    mutable.headIndent = base + hang
                    block.addAttribute(.paragraphStyle, value: mutable, range: line)
                }
                while next < colours.count, colours[next].range.location < NSMaxRange(line) {
                    block.addAttribute(.foregroundColor, value: colours[next].colour,
                                       range: colours[next].range)
                    next += 1
                }
                location = NSMaxRange(line)
            }
        }

        /// The token colours of a fenced block, in source order.
        ///
        /// They are painted over the base attributes so the background tint
        /// and paragraph style survive; only the foreground colour is
        /// overwritten, and only where the tokeniser actually found something.
        /// An unknown or absent info string leaves the block plain, which is
        /// the honest outcome — guessing the language from the body would
        /// colour prose as code.
        private func tokenColours(_ code: String, language: String?,
                                  limit: Int) -> [(range: NSRange, colour: NSColor)] {
            guard let language, !language.isEmpty,
                  let spec = Languages.spec(forLanguageName: language) else { return [] }

            let palette = CodePalette.adaptive
            return SyntaxHighlighter.tokenize(code, spec: spec).compactMap { token in
                guard let colour = palette.color(for: token.kind) else { return nil }
                let range = NSRange(location: token.location, length: token.length)
                return NSMaxRange(range) <= limit ? (range, colour) : nil
            }
        }

        private func append(quote: BlockQuote, to output: NSMutableAttributedString, indent: Int) {
            // GitHub alert syntax: `> [!NOTE]` and friends. Recognising it costs
            // nothing and these show up constantly in READMEs.
            var children = Array(quote.children)
            var label: String?
            if let first = children.first as? Paragraph,
               let text = first.child(at: 0) as? Markdown.Text,
               let alert = Self.alertLabel(text.string) {
                label = alert.title
                if let stripped = Self.stripAlertMarker(first) {
                    children[0] = stripped
                } else {
                    children.removeFirst()
                }
            }

            if let label {
                let tag = NSMutableAttributedString(string: label + "\n")
                let paragraph = baseParagraph(indent: indent + 1)
                tag.addAttributes([
                    .font: NSFont.systemFont(ofSize: bodySize - 1, weight: .semibold),
                    .foregroundColor: Prose.headings,
                    .paragraphStyle: paragraph,
                ], range: NSRange(location: 0, length: tag.length))
                output.append(tag)
            }

            let marginTop = collapsedBefore(25.6, output)
            let start = output.length
            for child in children { appendBlock(child, to: output, indent: indent + 1) }
            guard output.length > start else { return }

            // Text sits 20 pt from the bar (4 pt bar + 16 pt padding), a
            // little closer than the list step.
            output.enumerateAttribute(.paragraphStyle,
                                      in: NSRange(location: start, length: output.length - start)) { value, sub, _ in
                guard let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
                else { return }
                style.firstLineHeadIndent -= 6
                style.headIndent -= 6
                style.tabStops = style.tabStops.map {
                    NSTextTab(textAlignment: $0.alignment, location: $0.location - 6)
                }
                output.addAttribute(.paragraphStyle, value: style, range: sub)
            }
            func adjust(at index: Int, _ change: (NSMutableParagraphStyle) -> Void) {
                let line = (output.string as NSString).lineRange(for: NSRange(location: index, length: 0))
                guard let style = (output.attribute(.paragraphStyle, at: index, effectiveRange: nil)
                                   as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
                else { return }
                change(style)
                output.addAttribute(.paragraphStyle, value: style, range: line)
            }
            output.enumerateAttribute(.foregroundColor,
                                      in: NSRange(location: start, length: output.length - start)) { value, sub, _ in
                if let color = value as? NSColor, color == Prose.body {
                    output.addAttribute(.foregroundColor, value: Prose.quotes, range: sub)
                }
            }
            adjust(at: start) { $0.paragraphSpacingBefore = max($0.paragraphSpacingBefore, marginTop) }
            adjust(at: output.length - 1) { $0.paragraphSpacing = max($0.paragraphSpacing, 25.6) }

            // Curly quotes around the first and last paragraph, as prose does.
            // Only around something: paragraphs can render to nothing (an
            // empty link, a stray tag), and then there may be no character
            // before the final newline to take the closing quote's style from.
            if children.first is Paragraph, children.last is Paragraph, output.length - start >= 2 {
                func plain(_ at: Int) -> [NSAttributedString.Key: Any] {
                    var attrs = output.attributes(at: at, effectiveRange: nil)
                    attrs[.backgroundColor] = nil
                    attrs[.qlInlineChip] = nil
                    attrs[.link] = nil
                    attrs[.attachment] = nil
                    return attrs
                }
                output.insert(NSAttributedString(string: "\u{201D}", attributes: plain(output.length - 2)),
                              at: output.length - 1)
                output.insert(NSAttributedString(string: "\u{201C}", attributes: plain(start)), at: start)
            }

            // Vertical bar in the margin, drawn by `BlockBackgroundLayoutManager`.
            // Nested quotes add their own level to the same run.
            let whole = NSRange(location: start, length: output.length - start)
            output.enumerateAttribute(.qlBlockquoteLevels, in: whole) { value, subrange, _ in
                let levels = (value as? [Int] ?? []) + [indent]
                output.addAttribute(.qlBlockquoteLevels, value: levels, range: subrange)
            }

            output.enumerateAttribute(.font, in: whole) { value, subrange, _ in
                guard let font = value as? NSFont,
                      !font.fontDescriptor.symbolicTraits.contains(.monoSpace) else { return }
                output.addAttribute(.font, value: font.adding(.italic), range: subrange)
            }
        }

        private func append(list: Markup, to output: NSMutableAttributedString,
                            indent: Int, ordered: Bool, start: Int) {
            listDepth += 1
            defer { listDepth -= 1 }
            var number = start
            for child in list.children {
                guard let item = child as? ListItem else { continue }

                let marker: String
                if let checkbox = item.checkbox {
                    marker = checkbox == .checked ? "☑︎\t" : "☐\t"
                } else if ordered {
                    marker = "\(number).\t"
                    number += 1
                } else {
                    marker = listNesting % 2 == 1 ? "•\t" : "◦\t"
                }

                // The marker is prefixed onto the item's first paragraph so it
                // shares that paragraph's hanging indent, which is what keeps
                // wrapped lines lined up under the text and not under the bullet.
                var children = Array(item.children)
                let head = NSMutableAttributedString(string: marker, attributes: [
                    .font: NSFont.systemFont(ofSize: bodySize),
                    .foregroundColor: ordered || item.checkbox != nil
                        ? Prose.counters : Prose.bullets,
                ])
                if let first = children.first as? Paragraph {
                    head.append(inline(of: first, style: .body(bodySize)))
                    children.removeFirst()
                }
                appendParagraph(head, to: output, indent: indent,
                                spacing: children.isEmpty ? 8 : 12, hanging: 26)

                for rest in children { appendBlock(rest, to: output, indent: indent + 1) }
                // A tag left open in one item does not reach into the next.
                dropStaleScopes()
            }
            closeList(in: output, isNested: indent > 0)
        }

        /// Closes a list with the normal paragraph gap, unless what ends it
        /// (a code band, a table) already keeps more room than that.
        private func closeList(in output: NSMutableAttributedString, isNested: Bool) {
            guard output.length > 0 else { return }
            let last = lastParagraph(of: output)
            if let style = output.attribute(.paragraphStyle, at: last.location,
                                            effectiveRange: nil) as? NSParagraphStyle,
               let mutable = style.mutableCopy() as? NSMutableParagraphStyle {
                mutable.paragraphSpacing = max(style.paragraphSpacing, isNested ? 12 : blockGap)
                output.addAttribute(.paragraphStyle, value: mutable, range: last)
            }
        }

        /// Tables are drawn as an image (`MarkdownTableImage`) when they fit;
        /// the monospaced grid below is the fallback for the rest.
        private func append(table: Markdown.Table, to output: NSMutableAttributedString, indent: Int) {
            guard let attachment = tableAttachment(for: table, indent: indent) else {
                appendTextGrid(table: table, to: output, indent: indent)
                return
            }
            append(tableImage: attachment, to: output, indent: indent)
        }

        private func append(tableImage attachment: NSTextAttachment,
                            to output: NSMutableAttributedString, indent: Int) {
            let paragraph = baseParagraph(indent: indent)
            paragraph.paragraphSpacingBefore = collapsedBefore(32, output)
            paragraph.paragraphSpacing = 32
            // The multiple scales the whole line, image included, and opened
            // a gap above the table as tall as a third of the table itself.
            paragraph.lineHeightMultiple = 1
            let run = NSMutableAttributedString(attachment: attachment)
            run.addAttribute(.paragraphStyle, value: paragraph,
                             range: NSRange(location: 0, length: run.length))
            output.append(run)
            output.append(newline())
        }

        private var tableHeaderStyle: InlineStyle {
            InlineStyle(size: bodySize - 1, weight: .semibold, color: Prose.headings)
        }

        private var tableBodyStyle: InlineStyle {
            InlineStyle(size: bodySize - 1, weight: .regular, color: Prose.body)
        }

        /// `nil` for tables too long, too many columns wide, or too wide to
        /// fit without breaking words.
        private func tableAttachment(for table: Markdown.Table, indent: Int) -> NSTextAttachment? {
            let bodyRows = Array(table.body.rows.prefix(Self.maxImageTableRows + 1))
            guard bodyRows.count <= Self.maxImageTableRows else { return nil }

            let header = Array(table.head.cells)
            let body = bodyRows.map { Array($0.cells) }
            let columns = max(header.count, body.map(\.count).max() ?? 0)
            guard columns > 0, columns <= Self.maxTableColumns else { return nil }

            func render(_ cells: [Markdown.Table.Cell], _ style: InlineStyle) -> [NSAttributedString] {
                cells.prefix(columns).map { Self.tableCell(inline(of: $0, style: style)) }
            }
            let rows = [render(header, tableHeaderStyle)] + body.map { render($0, tableBodyStyle) }
            return tableAttachment(rows: rows, columns: columns,
                                   alignments: Array(table.columnAlignments), indent: indent)
        }

        /// `rows[0]` is the header. Short rows and a short `alignments` are
        /// padded out to `columns`.
        private func tableAttachment(rows: [[NSAttributedString]], columns: Int,
                                     alignments: [Markdown.Table.ColumnAlignment?],
                                     indent: Int) -> NSTextAttachment? {
            let rows = rows.map { row in
                Array(row.prefix(columns)) + Array(repeating: NSAttributedString(), count: max(0, columns - row.count))
            }
            var alignments = Array(alignments.prefix(columns))
            alignments += Array(repeating: nil, count: columns - alignments.count)

            let font = NSFont.systemFont(ofSize: bodySize - 1)
            let style = MarkdownTableImage.Style(
                border: Prose.tdBorder,
                headerBorder: Prose.thBorder,
                lineHeight: ceil(font.ascender - font.descender + font.leading)
            )
            guard let image = MarkdownTableImage.render(
                rows: rows, alignments: alignments,
                availableWidth: Self.tableWidth - CGFloat(indent) * 22, style: style
            ) else { return nil }

            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = CGRect(origin: .zero, size: image.size)
            return attachment
        }

        /// One cell's text, ready to be drawn. Links are stripped of their
        /// click target: inside an image nothing is clickable, and a tooltip
        /// that never shows is just noise.
        private static func tableCell(_ text: NSMutableAttributedString) -> NSAttributedString {
            let whole = NSRange(location: 0, length: text.length)
            text.removeAttribute(.link, range: whole)
            text.removeAttribute(.toolTip, range: whole)
            // A cell is drawn without the layout manager that paints chips.
            text.enumerateAttribute(.qlInlineChip, in: whole) { value, range, _ in
                guard let color = value as? NSColor else { return }
                text.addAttribute(.backgroundColor, value: color, range: range)
            }
            text.removeAttribute(.qlInlineChip, range: whole)
            if text.length > Self.maxCellCharacters {
                // Cut on a grapheme boundary so an emoji is not split in half.
                let cut = (text.string as NSString)
                    .rangeOfComposedCharacterSequence(at: Self.maxCellCharacters).location
                let tail = NSRange(location: cut, length: text.length - cut)
                text.replaceCharacters(in: tail, with: "…")
            }
            return text
        }

        /// Tables as a monospaced, column-aligned block.
        ///
        /// TextKit has no table layout: `NSTextTable` exists but only works
        /// through the RTF importer and lays out badly in a plain text view.
        /// A fixed-pitch grid can hard-wrap anything, so it takes the tables
        /// the image cannot draw.
        ///
        /// The grid is laid out to a character budget derived from the preview's
        /// actual width. Sizing every column to its widest cell and letting the
        /// line run off the edge is what a README's four-column feature matrix
        /// does immediately, and with `byClipping` set the overflow is not even
        /// scrollable — it is simply gone. So columns are squeezed widest-first
        /// until the row fits, and the cells that were squeezed wrap onto extra
        /// physical lines inside their column.
        private func appendTextGrid(table: Markdown.Table, to output: NSMutableAttributedString, indent: Int) {
            var rows: [[String]] = []
            // `cells` is a lazy sequence, so the maps need materialising.
            // Bounded in both directions: the grid is plain text, and a
            // generated table with thousands of rows or columns would
            // become hundreds of megabytes of padding.
            rows.append(Array(table.head.cells.prefix(Self.maxTableColumns)).map(Self.cellText))
            for row in table.body.rows.prefix(Self.maxTableRows) {
                rows.append(Array(row.cells.prefix(Self.maxTableColumns)).map(Self.cellText))
            }
            guard rows.contains(where: { !$0.isEmpty }) else { return }

            let columns = rows.map(\.count).max() ?? 0
            guard columns > 0 else { return }

            let cellFont = monospace(size: bodySize - 2)
            var widths = [Int](repeating: 1, count: columns)
            for row in rows {
                for (index, cell) in row.enumerated() where index < columns {
                    widths[index] = max(widths[index], cell.count)
                }
            }
            Self.shrink(&widths, toFit: Self.columnBudget(font: cellFont, columns: columns))
            let alignments = table.columnAlignments

            func pad(_ cell: String, _ column: Int) -> String {
                let width = widths[column]
                let alignment = column < alignments.count ? alignments[column] : nil
                let slack = max(0, width - cell.count)
                switch alignment {
                case .right:
                    return String(repeating: " ", count: slack) + cell
                case .center:
                    let left = slack / 2
                    return String(repeating: " ", count: left) + cell
                        + String(repeating: " ", count: slack - left)
                default:
                    return cell + String(repeating: " ", count: slack)
                }
            }

            /// One logical row as however many physical lines its tallest
            /// wrapped cell needs.
            func lines(of row: [String]) -> [String] {
                let wrapped = (0..<columns).map {
                    Self.wrap($0 < row.count ? row[$0] : "", width: widths[$0])
                }
                let height = wrapped.map(\.count).max() ?? 1
                return (0..<height).map { line in
                    (0..<columns).map {
                        pad(line < wrapped[$0].count ? wrapped[$0][line] : "", $0)
                    }.joined(separator: Self.tableSeparator)
                }
            }

            let headerLines = lines(of: rows[0])
            var body = headerLines
            body.append(widths.map { String(repeating: "─", count: $0) }
                .joined(separator: Self.tableRule))
            for row in rows.dropFirst() { body.append(contentsOf: lines(of: row)) }
            let hidden = table.body.childCount - Self.maxTableRows
            if hidden > 0 { body.append("… \(Human.integer(hidden)) more rows not shown") }

            let block = NSMutableAttributedString(string: body.joined(separator: "\n") + "\n")
            let paragraph = baseParagraph(indent: indent, aligned: false)
            paragraph.paragraphSpacing = blockGap
            paragraph.lineBreakMode = .byClipping
            block.addAttributes([
                .font: cellFont,
                .foregroundColor: theme.foreground.nsColor,
                .paragraphStyle: paragraph,
            ], range: NSRange(location: 0, length: block.length))

            // Header row in bold, so the grid has a readable top edge. Measured
            // in UTF-16 units because that is what an `NSRange` counts.
            let headerLength = (headerLines.joined(separator: "\n") as NSString).length
            if headerLength > 0 {
                block.addAttribute(.font, value: monospaceBold(size: bodySize - 2),
                                   range: NSRange(location: 0, length: headerLength))
            }
            output.append(block)
        }

        /// A table cell flattened to one line of plain text.
        ///
        /// Cells legitimately contain `<br>` and soft breaks; left in, a newline
        /// inside a cell would shear the whole grid apart.
        ///
        /// Capped at `maxCellCharacters`: a cell holding a base64 data URI
        /// would otherwise wrap into thousands of grid lines.
        private static func cellText(_ cell: Markdown.Table.Cell) -> String {
            let text = cell.plainText
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\t", with: " ")
                .trimmingCharacters(in: .whitespaces)
            guard text.count > maxCellCharacters else { return text }
            return String(text.prefix(maxCellCharacters)) + "…"
        }

        private static let maxTableRows = 2_000
        private static let maxImageTableRows = 300
        private static let maxTableColumns = 24
        private static let maxCellCharacters = 500

        private static let tableSeparator = "  │  "
        private static let tableRule = "──┼──"

        /// Widest the grid may be, in points: the preview's 820 pt minus its
        /// 28 pt insets, with slack for a rounded-up glyph advance.
        /// Matches `BlockBackgroundLayoutManager.blockPaddingY`.
        private static let bandPadding: CGFloat = 12

        private static let tableWidth: CGFloat = 750

        /// How many characters of *cell content* fit on one line, once the
        /// separators between the columns are paid for.
        private static func columnBudget(font: NSFont, columns: Int) -> Int {
            // Measured rather than assumed: the theme's monospaced face is
            // configurable and Menlo's advance is not a round number.
            let advance = ("0" as NSString).size(withAttributes: [.font: font]).width
            let total = Int((tableWidth / max(advance, 1)).rounded(.down))
            let separators = tableSeparator.count * max(0, columns - 1)
            return max(columns * 3, total - separators)
        }

        /// Squeezes the widest column repeatedly until the row fits.
        ///
        /// Proportional scaling would be one line, but it shaves the narrow
        /// columns too — a `Yes`/`No` column has nothing to give. Taking from
        /// whichever column is currently widest leaves the short ones intact and
        /// wraps only the prose that made the table too wide in the first place.
        ///
        /// Done as one cap rather than one character at a time: find the
        /// largest width `c` such that capping every column at `c` fits, then
        /// hand the leftover characters to the columns that were capped. Same
        /// result as the loop it replaced, without its width × columns cost.
        private static func shrink(_ widths: inout [Int], toFit budget: Int) {
            guard widths.reduce(0, +) > budget, let widest = widths.max() else { return }
            let floorWidth = max(3, min(8, budget / max(widths.count, 1)))
            func total(_ cap: Int) -> Int { widths.reduce(0) { $0 + min($1, cap) } }
            var low = floorWidth, high = widest
            while low < high {
                let mid = (low + high + 1) / 2
                if total(mid) <= budget { low = mid } else { high = mid - 1 }
            }
            let cap = low
            var spare = budget - total(cap)
            for index in widths.indices {
                let capped = min(widths[index], cap)
                if widths[index] > cap, spare > 0 {
                    widths[index] = capped + 1
                    spare -= 1
                } else {
                    widths[index] = capped
                }
            }
        }

        /// Greedy word wrap, hard-breaking any single word wider than the column.
        private static func wrap(_ text: String, width: Int) -> [String] {
            guard width > 0 else { return [""] }
            guard text.count > width else { return [text] }

            var lines: [String] = []
            var current = ""

            var currentCount = 0

            // Walks characters once. Re-slicing a String with `dropFirst`
            // per line made one long unbroken word quadratic.
            func place(_ word: [Character]) {
                var start = 0
                while word.count - start > width {
                    lines.append(String(word[start..<(start + width)]))
                    start += width
                }
                current = String(word[start...])
                currentCount = word.count - start
            }

            for word in text.split(separator: " ", omittingEmptySubsequences: true) {
                let word = Array(word)
                if current.isEmpty {
                    place(word)
                } else if currentCount + 1 + word.count <= width {
                    current += " " + String(word)
                    currentCount += 1 + word.count
                } else {
                    lines.append(current)
                    place(word)
                }
            }
            if !current.isEmpty || lines.isEmpty { lines.append(current) }
            return lines
        }

        private func appendRule(to output: NSMutableAttributedString, indent: Int) {
            let rule = NSMutableAttributedString(string: " \n")
            let paragraph = baseParagraph(indent: indent)
            paragraph.paragraphSpacingBefore = collapsedBefore(48, output)
            paragraph.paragraphSpacing = 48
            pendingSuppress = true
            rule.addAttributes([
                .font: NSFont.systemFont(ofSize: 3),
                .paragraphStyle: paragraph,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
                .underlineColor: Prose.hr,
            ], range: NSRange(location: 0, length: rule.length))
            output.append(rule)
        }

        // MARK: Inlines

        func inline(of markup: Markup, style: InlineStyle) -> NSMutableAttributedString {
            let output = NSMutableAttributedString()
            nested(()) {
                // `a <b>c</b> d` arrives as five siblings, the tags two of
                // them, so what a tag changes has to outlive its own node.
                var html = HTMLInline(style: style)
                var followsTag = false
                for child in markup.children {
                    if let tag = child as? InlineHTML {
                        for token in MarkdownHTML.tokens(tag.rawHTML) {
                            // A tag that says nothing about text is dropped;
                            // what it encloses stays.
                            _ = appendInline(token, to: output, state: &html)
                        }
                        followsTag = true
                        continue
                    }
                    let piece = renderInline(child, style: html.style)
                    // `a <!-- note --> b` must not keep both of its spaces.
                    if followsTag, child is Text, Self.endsInBlank(output),
                       let trimmed = piece.mutableCopy() as? NSMutableAttributedString {
                        var spaces = 0
                        while spaces < trimmed.length, trimmed.mutableString.character(at: spaces) == 0x20 {
                            spaces += 1
                        }
                        trimmed.deleteCharacters(in: NSRange(location: 0, length: spaces))
                        output.append(trimmed)
                    } else {
                        output.append(piece)
                    }
                    followsTag = false
                }
            }
            return output
        }

        private func renderInline(_ markup: Markup, style: InlineStyle) -> NSAttributedString {
            switch markup {
            case let text as Markdown.Text:
                return NSAttributedString(string: text.string, attributes: attributes(for: style))
            case is SoftBreak:
                return NSAttributedString(string: " ", attributes: attributes(for: style))
            case is LineBreak:
                return NSAttributedString(string: "\u{2028}", attributes: attributes(for: style))
            case let code as InlineCode:
                var inner = style
                inner.isMono = true
                if style.color == Prose.body { inner.color = Prose.headings }
                return NSAttributedString(string: code.code, attributes: attributes(for: inner))
            case let emphasis as Emphasis:
                return inline(of: emphasis, style: style.italic())
            case let strong as Strong:
                var bold = style.bolder()
                if style.color == Prose.body { bold.color = Prose.headings }
                return inline(of: strong, style: bold)
            case let strike as Strikethrough:
                let output = inline(of: strike, style: style)
                output.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue,
                                    range: NSRange(location: 0, length: output.length))
                return output
            case let link as Link:
                var linked = style
                linked.weight = .medium
                linked.color = Prose.headings
                let output = inline(of: link, style: linked)
                output.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue,
                                    range: NSRange(location: 0, length: output.length))
                if let destination = link.destination, let url = linkTarget(destination) {
                    let whole = NSRange(location: 0, length: output.length)
                    output.addAttribute(.link, value: url, range: whole)
                    // The tooltip shows where the click will actually go, which
                    // matters more here than in a browser: there is no status
                    // bar and no address bar to check afterwards.
                    output.addAttribute(.toolTip, value: url.absoluteString, range: whole)
                }
                return output
            case let image as Image:
                return self.image(source: image.source, label: image.plainText, style: style)
            case let symbol as SymbolLink:
                var attributes = attributes(for: style)
                attributes[.font] = monospace(size: style.size - 1)
                return NSAttributedString(string: symbol.destination ?? "", attributes: attributes)
            default:
                return inline(of: markup, style: style)
            }
        }

        private func attributes(for style: InlineStyle) -> [NSAttributedString.Key: Any] {
            var font: NSFont
            if style.isMono {
                let size = style.size * 0.875
                font = style.weight.rawValue >= NSFont.Weight.semibold.rawValue
                    ? monospaceBold(size: size) : monospace(size: size)
            } else {
                font = NSFont.systemFont(ofSize: style.size, weight: style.weight)
            }
            if style.isItalic {
                font = font.adding(.italic)
            }
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: style.color]
            if style.isUnderlined { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if style.isStruck { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if style.isMono {
                attributes[.qlInlineChip] = Prose.codeChip
            } else if style.isMarked {
                attributes[.backgroundColor] = NSColor.systemYellow.withAlphaComponent(0.35)
            }
            if style.baseline != 0 { attributes[.baselineOffset] = style.baseline }
            if let link = style.link {
                attributes[.link] = link
                attributes[.toolTip] = link.absoluteString
            }
            return attributes
        }

        // MARK: HTML

        /// How deep HTML elements are tracked, and how many inline tags may be
        /// open at once. Past either a tag is ignored and its content kept.
        private static let maxHTMLScopes = 64
        private static let maxInlineTags = 32

        /// A block-level HTML element that is open. `<details>` or
        /// `<div align="center">` are opened by one block of the document and
        /// closed by a later one, with ordinary Markdown in between, so they
        /// are kept here and not on anyone's stack.
        private struct HTMLScope {
            enum Kind: Equatable {
                case container, details, summary, heading(Int), list(ordered: Bool), item, term, definition, quote

                /// Whether what is inside sits one level in.
                var indents: Bool {
                    switch self {
                    case .details, .list, .definition, .quote: true
                    default: false
                    }
                }

                var isList: Bool {
                    if case .list = self { true } else { false }
                }

                /// One line of text by nature, so never left open for the
                /// Markdown that follows.
                var endsWithItsBlock: Bool {
                    switch self {
                    case .heading, .summary, .term: true
                    default: false
                    }
                }
            }

            let name: String
            let kind: Kind
            /// `Context.depth` where it was opened. Only blocks at that depth
            /// are its content or may close it.
            let depth: Int
            var alignment: NSTextAlignment?
            /// The number the next item of an ordered list gets.
            var counter = 1
            /// An item whose bullet has not been written yet.
            var needsMarker = false
            var hasContent = false
        }

        /// The inline tags open at one point in a line, and the style text
        /// has there.
        private struct HTMLInline {
            var style: InlineStyle
            var open: [(name: String, outer: InlineStyle)] = []
        }

        private struct HTMLTable {
            struct Cell {
                let text: NSAttributedString
                let alignment: NSTextAlignment?
            }

            var rows: [[Cell]] = []
            var rowIsOpen = false
            var inCell = false
            var cellIsHeader = false
            var cellAlignment: NSTextAlignment?
            /// Tables inside a cell of this one. Their text joins the cell.
            var nested = 0
        }

        private static func scopeKind(_ name: String) -> HTMLScope.Kind? {
            switch name {
            case "div", "p", "center", "section", "article", "header", "footer", "main", "nav",
                 "aside", "figure", "figcaption", "address", "form", "fieldset", "dl":
                return .container
            case "details": return .details
            case "summary": return .summary
            case "h1": return .heading(1)
            case "h2": return .heading(2)
            case "h3": return .heading(3)
            case "h4": return .heading(4)
            case "h5": return .heading(5)
            case "h6": return .heading(6)
            case "ul", "menu": return .list(ordered: false)
            case "ol": return .list(ordered: true)
            case "li": return .item
            case "dt": return .term
            case "dd": return .definition
            case "blockquote": return .quote
            default: return nil
            }
        }

        /// Forgets elements opened inside a block that has ended: a `<div>`
        /// left open in a list item does not reach the paragraph after the
        /// list.
        private func dropStaleScopes() {
            guard !htmlScopes.isEmpty else { return }
            htmlScopes.removeAll { $0.depth > depth }
        }

        /// Levels the open elements push a block at this depth in by.
        private var htmlIndent: Int {
            htmlScopes.reduce(0) { $0 + ($1.depth == depth && $1.kind.indents ? 1 : 0) }
        }

        private var htmlAlignment: NSTextAlignment? {
            htmlScopes.last { $0.alignment != nil }?.alignment
        }

        /// One block of raw HTML, drawn as what it describes: its text as
        /// paragraphs, headings, list items and tables, its images as
        /// images. Elements it opens and does not close stay open for the
        /// blocks that follow.
        ///
        /// This is not a browser. Tags are read for what they say about
        /// text, `align` and the size of an image are honoured, and CSS is
        /// not; a tag that means nothing here is dropped and its content
        /// kept.
        private func appendHTML(_ raw: String, to output: NSMutableAttributedString, indent: Int) {
            let tokens = MarkdownHTML.tokens(raw)
            let suppressedOnEntry = suppressTop
            var index = 0
            var emitted = false
            var pending = NSMutableAttributedString()
            var table: HTMLTable?
            var inline = HTMLInline(style: .body(bodySize))

            var top: HTMLScope? {
                htmlScopes.last.flatMap { $0.depth == depth ? $0 : nil }
            }

            /// The style of text right after a block-level tag.
            func baseStyle() -> InlineStyle {
                if let table, table.inCell {
                    return table.cellIsHeader ? tableHeaderStyle : tableBodyStyle
                }
                switch top?.kind {
                case .heading(let level): return headingStyle(level)
                case .summary, .term: return InlineStyle(size: bodySize, weight: .semibold, color: Prose.headings)
                default: return .body(bodySize)
                }
            }

            /// Every block written after the first is the next block as far
            /// as `h2 + *` goes.
            func begin() {
                if emitted {
                    suppressTop = pendingSuppress
                    pendingSuppress = false
                }
                emitted = true
            }

            /// The open item that has yet to get its bullet, looking out
            /// through a `<p>` or `<div>` inside it.
            func itemAwaitingMarker() -> Int? {
                var candidate = htmlScopes.count - 1
                while candidate >= 0, htmlScopes[candidate].depth == depth {
                    switch htmlScopes[candidate].kind {
                    case .item: return htmlScopes[candidate].needsMarker ? candidate : nil
                    case .container: candidate -= 1
                    default: return nil
                    }
                }
                return nil
            }

            func emit(_ text: NSMutableAttributedString) {
                let level = indent + htmlIndent
                if let item = itemAwaitingMarker() {
                    let list = htmlScopes[..<item].lastIndex { $0.depth == depth && $0.kind.isList }
                    let marker: String
                    let colour: NSColor
                    if let list, htmlScopes[list].kind == .list(ordered: true) {
                        marker = "\(htmlScopes[list].counter).\t"
                        htmlScopes[list].counter &+= 1
                        colour = Prose.counters
                    } else {
                        marker = listNesting % 2 == 1 ? "•\t" : "◦\t"
                        colour = Prose.bullets
                    }
                    htmlScopes[item].needsMarker = false
                    for position in htmlScopes.indices
                    where htmlScopes[position].depth == depth && htmlScopes[position].kind.isList {
                        htmlScopes[position].hasContent = true
                    }
                    let head = NSMutableAttributedString(string: marker, attributes: [
                        .font: NSFont.systemFont(ofSize: bodySize),
                        .foregroundColor: colour,
                    ])
                    head.append(text)
                    // The list itself counts as a level; its bullets hang
                    // out into it, as a Markdown list's do.
                    appendParagraph(head, to: output, indent: list == nil ? level : level - 1,
                                    spacing: 8, hanging: 26)
                    return
                }
                switch top?.kind {
                case .heading(let number):
                    appendHeading(text, level: number, to: output, indent: level)
                case .summary:
                    text.insert(NSAttributedString(string: "▾ ", attributes: attributes(for: baseStyle())), at: 0)
                    let isInDetails = htmlScopes.contains { $0.depth == depth && $0.kind == .details }
                    appendParagraph(text, to: output, indent: isInDetails ? level - 1 : level, spacing: 12)
                case .term:
                    appendParagraph(text, to: output, indent: level, spacing: 4)
                default:
                    let isInList = htmlScopes.contains { $0.depth == depth && $0.kind.isList }
                    appendParagraph(text, to: output, indent: level, spacing: isInList ? 8 : blockGap)
                }
            }

            /// Ends the paragraph being collected.
            func flush() {
                let text = pending
                pending = NSMutableAttributedString()
                inline = HTMLInline(style: baseStyle())
                Self.trimBlanks(text)
                guard text.length > 0 else { return }
                begin()
                emit(text)
            }

            func pop(from position: Int) {
                let closed = Array(htmlScopes[position...])
                htmlScopes.removeSubrange(position...)
                for scope in closed.reversed() where scope.kind.isList && scope.hasContent {
                    closeList(in: output,
                              isNested: htmlScopes.contains { $0.depth == depth && $0.kind.isList })
                }
            }

            /// The end tags HTML lets an author leave out.
            func closeImplied(by name: String) {
                if top?.name == "p" { pop(from: htmlScopes.count - 1) }
                let closes: (HTMLScope.Kind) -> Bool
                switch name {
                case "li": closes = { $0 == .item }
                case "dt", "dd": closes = { $0 == .term || $0 == .definition }
                default: return
                }
                var candidate = htmlScopes.count - 1
                while candidate >= 0, htmlScopes[candidate].depth == depth {
                    let scope = htmlScopes[candidate]
                    if closes(scope.kind) {
                        pop(from: candidate)
                        return
                    }
                    if scope.kind.isList || scope.name == "dl" { return }
                    candidate -= 1
                }
            }

            /// A block-level tag inside a table cell is a line break there.
            func breakLine() {
                guard pending.length > 0,
                      pending.mutableString.character(at: pending.length - 1) != 0x2028 else { return }
                pending.append(NSAttributedString(string: "\u{2028}", attributes: attributes(for: inline.style)))
            }

            func finishCell() {
                guard var current = table, current.inCell else { return }
                let text = pending
                pending = NSMutableAttributedString()
                Self.trimBlanks(text)
                if let last = current.rows.indices.last, current.rows[last].count < Self.maxTableColumns {
                    current.rows[last].append(.init(text: text, alignment: current.cellAlignment))
                }
                current.inCell = false
                table = current
                inline = HTMLInline(style: baseStyle())
            }

            func startRow() {
                guard var current = table else { return }
                current.rowIsOpen = true
                if current.rows.count < Self.maxTableRows { current.rows.append([]) }
                table = current
            }

            func emitTable() {
                guard let finished = table else { return }
                table = nil
                inline = HTMLInline(style: baseStyle())
                let rows = finished.rows.filter { !$0.isEmpty }
                let columns = rows.map(\.count).max() ?? 0
                guard columns > 0 else { return }
                let level = indent + htmlIndent

                func hasImage(_ cell: HTMLTable.Cell) -> Bool {
                    cell.text.containsAttachments(in: NSRange(location: 0, length: cell.text.length))
                }
                // An image cannot be drawn into the image of a table, and a
                // table of screenshots is a layout more than it is a table.
                if rows.count <= Self.maxImageTableRows + 1, !rows.contains(where: { $0.contains(where: hasImage) }) {
                    let cells = rows.map { row in
                        row.map { Self.tableCell(NSMutableAttributedString(attributedString: $0.text)) }
                    }
                    let alignments = rows[0].map { cell -> Markdown.Table.ColumnAlignment? in
                        switch cell.alignment {
                        case .center: .center
                        case .right: .right
                        case .left: .left
                        default: nil
                        }
                    }
                    if let attachment = tableAttachment(rows: cells, columns: columns,
                                                        alignments: alignments, indent: level) {
                        begin()
                        append(tableImage: attachment, to: output, indent: level)
                        return
                    }
                }
                // Otherwise a row is a line: its cells side by side when they
                // hold pictures, one under the other when they hold text.
                for row in rows {
                    let cells = row.filter { $0.text.length > 0 }
                    guard !cells.isEmpty else { continue }
                    if cells.contains(where: hasImage) {
                        let line = NSMutableAttributedString()
                        for cell in cells {
                            if line.length > 0 { line.append(NSAttributedString(string: "\u{2003}")) }
                            line.append(cell.text)
                        }
                        begin()
                        appendParagraph(line, to: output, indent: level, spacing: blockGap)
                    } else {
                        for (position, cell) in cells.enumerated() {
                            begin()
                            appendParagraph(NSMutableAttributedString(attributedString: cell.text),
                                            to: output, indent: level,
                                            spacing: position == cells.count - 1 ? blockGap : 4)
                        }
                    }
                }
            }

            /// `<pre>` up to its end tag, as a code block.
            func appendPreformatted() {
                var code = ""
                var language: String?
                collecting: while index < tokens.count {
                    let token = tokens[index]
                    index += 1
                    switch token {
                    case .text(let text):
                        code += text
                    case .open(let tag):
                        if tag.name == "br" { code += "\n" }
                        if tag.name == "code", language == nil {
                            language = tag.attributes["class"]?.split(separator: " ")
                                .first { $0.hasPrefix("language-") }
                                .map { String($0.dropFirst("language-".count)) }
                        }
                    case .close(let name):
                        if name == "pre" { break collecting }
                    }
                }
                code = code.trimmingCharacters(in: .newlines)
                guard !code.isEmpty else { return }
                begin()
                append(codeText: code, language: language, to: output, indent: indent + htmlIndent)
            }

            /// `true` when `name` belongs to a table and has been dealt with.
            func openTablePart(_ tag: MarkdownHTML.Tag) -> Bool {
                switch tag.name {
                case "table":
                    if table == nil {
                        flush()
                        table = HTMLTable()
                    } else {
                        table?.nested += 1
                        breakLine()
                    }
                case "tr", "td", "th":
                    if table == nil {
                        flush()
                        table = HTMLTable()
                    }
                    if let nested = table?.nested, nested > 0 {
                        if tag.name == "tr" { breakLine() } else if pending.length > 0 {
                            _ = appendInline(.text(" "), to: pending, state: &inline)
                        }
                        break
                    }
                    finishCell()
                    if tag.name == "tr" {
                        startRow()
                    } else {
                        if table?.rowIsOpen != true { startRow() }
                        table?.inCell = true
                        table?.cellIsHeader = tag.name == "th"
                        table?.cellAlignment = MarkdownHTML.alignment(of: tag)
                        inline = HTMLInline(style: baseStyle())
                    }
                case "thead", "tbody", "tfoot", "caption", "colgroup":
                    break
                default:
                    return false
                }
                return true
            }

            func closeTablePart(_ name: String) -> Bool {
                switch name {
                case "table":
                    guard let current = table else { break }
                    if current.nested > 0 {
                        table?.nested -= 1
                    } else {
                        finishCell()
                        emitTable()
                    }
                case "tr", "td", "th":
                    guard let current = table, current.nested == 0 else { break }
                    finishCell()
                    if name == "tr" { table?.rowIsOpen = false }
                case "thead", "tbody", "tfoot", "caption", "colgroup":
                    break
                default:
                    return false
                }
                return true
            }

            func open(_ tag: MarkdownHTML.Tag) {
                if openTablePart(tag) { return }
                // Between the cells of a table there is nothing to show.
                if let table, !table.inCell { return }
                let isInCell = table != nil

                if tag.name == "hr" {
                    if isInCell {
                        breakLine()
                    } else {
                        flush()
                        begin()
                        appendRule(to: output, indent: indent + htmlIndent)
                    }
                } else if tag.name == "pre", !isInCell {
                    flush()
                    appendPreformatted()
                } else if let kind = Self.scopeKind(tag.name) {
                    if isInCell {
                        breakLine()
                        return
                    }
                    flush()
                    closeImplied(by: tag.name)
                    guard htmlScopes.count < Self.maxHTMLScopes else { return }
                    var scope = HTMLScope(name: tag.name, kind: kind, depth: depth)
                    scope.alignment = MarkdownHTML.alignment(of: tag)
                    scope.needsMarker = kind == .item
                    if kind == .list(ordered: true), let start = tag.attributes["start"].flatMap({ Int($0) }) {
                        scope.counter = start
                    }
                    htmlScopes.append(scope)
                    inline = HTMLInline(style: baseStyle())
                } else {
                    _ = appendInline(.open(tag), to: pending, state: &inline)
                }
            }

            func close(_ name: String) {
                if closeTablePart(name) { return }
                if let table, !table.inCell { return }
                if appendInline(.close(name), to: pending, state: &inline) { return }
                guard name == "pre" || Self.scopeKind(name) != nil else { return }
                if table != nil {
                    breakLine()
                    return
                }
                flush()
                if let position = htmlScopes.lastIndex(where: { $0.name == name && $0.depth == depth }) {
                    pop(from: position)
                }
                inline = HTMLInline(style: baseStyle())
            }

            inline = HTMLInline(style: baseStyle())
            while index < tokens.count {
                let token = tokens[index]
                index += 1
                switch token {
                case .text:
                    if let table, !table.inCell { continue }
                    _ = appendInline(token, to: pending, state: &inline)
                case .open(let tag):
                    open(tag)
                case .close(let name):
                    close(name)
                }
            }

            if table != nil {
                finishCell()
                emitTable()
            } else {
                flush()
            }
            htmlScopes.removeAll { $0.depth == depth && $0.kind.endsWithItsBlock }
            // A block that showed nothing, a comment say, is not what the
            // heading before it is followed by.
            if !emitted { pendingSuppress = suppressedOnEntry }
        }

        /// Text, and the tags that only change how text looks. `false` for
        /// any other tag, which is then the caller's to deal with or to drop.
        private func appendInline(_ token: MarkdownHTML.Token, to output: NSMutableAttributedString,
                                  state: inout HTMLInline) -> Bool {
            switch token {
            case .text(let string):
                var text = MarkdownHTML.collapsingWhitespace(string)
                if text.hasPrefix(" "), Self.endsInBlank(output) { text.removeFirst() }
                if !text.isEmpty {
                    output.append(NSAttributedString(string: text, attributes: attributes(for: state.style)))
                }
                return true
            case .open(let tag):
                if let leaf = htmlLeaf(tag, style: state.style) {
                    output.append(leaf)
                    return true
                }
                guard let style = htmlStyle(tag, over: state.style) else { return false }
                if state.open.count < Self.maxInlineTags {
                    state.open.append((tag.name, state.style))
                    state.style = style
                }
                return true
            case .close(let name):
                guard let position = state.open.lastIndex(where: { $0.name == name }) else { return false }
                state.style = state.open[position].outer
                state.open.removeSubrange(position...)
                return true
            }
        }

        /// What a tag with no content of its own puts in the line, or `nil`
        /// when `tag` is not one of those.
        private func htmlLeaf(_ tag: MarkdownHTML.Tag, style: InlineStyle) -> NSAttributedString? {
            switch tag.name {
            case "br":
                return NSAttributedString(string: "\u{2028}", attributes: attributes(for: style))
            case "img":
                return image(source: tag.attributes["src"], label: tag.attributes["alt"] ?? "",
                             width: tag.attributes["width"], height: tag.attributes["height"], style: style)
            case "input":
                guard tag.attributes["type"]?.lowercased() == "checkbox" else { return NSAttributedString() }
                var attributes = attributes(for: style)
                attributes[.foregroundColor] = Prose.counters
                return NSAttributedString(string: tag.attributes["checked"] != nil ? "☑︎ " : "☐ ",
                                          attributes: attributes)
            case "wbr", "source", "track", "link", "meta", "col", "area", "param":
                return NSAttributedString()
            default:
                return nil
            }
        }

        /// The style of text inside `tag`, or `nil` for a tag that says
        /// nothing about text.
        private func htmlStyle(_ tag: MarkdownHTML.Tag, over style: InlineStyle) -> InlineStyle? {
            var inner = style
            switch tag.name {
            case "b", "strong":
                inner = style.bolder()
                if style.color == Prose.body { inner.color = Prose.headings }
            case "i", "em", "cite", "var", "dfn":
                inner.isItalic = true
            case "u", "ins":
                inner.isUnderlined = true
            case "s", "del", "strike":
                inner.isStruck = true
            case "code", "tt", "samp":
                inner.isMono = true
                if style.color == Prose.body { inner.color = Prose.headings }
            case "kbd":
                inner.isMono = true
            case "mark":
                inner.isMarked = true
            case "sub":
                inner.size = max(6, style.size * 0.75)
                inner.baseline = style.baseline - style.size * 0.15
            case "sup":
                inner.size = max(6, style.size * 0.75)
                inner.baseline = style.baseline + style.size * 0.35
            case "small":
                inner.size = max(6, style.size * 0.85)
            case "big":
                inner.size = min(72, style.size * 1.15)
            case "a":
                // `<a name="top">` marks a place and links nowhere.
                guard let destination = tag.attributes["href"] else { break }
                inner.weight = .medium
                inner.color = Prose.headings
                inner.isUnderlined = true
                inner.link = linkTarget(destination)
            case "span", "font", "abbr", "time", "q", "label", "bdi", "bdo", "nobr", "acronym", "data", "ruby":
                break
            default:
                return nil
            }
            return inner
        }

        private static func isBlank(_ unit: unichar) -> Bool {
            unit == 0x20 || unit == 0x2028
        }

        /// Whether a space appended to `text` would show as a second space,
        /// or as one at the start of a line.
        private static func endsInBlank(_ text: NSMutableAttributedString) -> Bool {
            text.length == 0 || isBlank(text.mutableString.character(at: text.length - 1))
        }

        /// Removes the spaces and line breaks around a paragraph.
        private static func trimBlanks(_ text: NSMutableAttributedString) {
            let string = text.mutableString
            var end = string.length
            while end > 0, isBlank(string.character(at: end - 1)) { end -= 1 }
            text.deleteCharacters(in: NSRange(location: end, length: string.length - end))
            var start = 0
            while start < string.length, isBlank(string.character(at: start)) { start += 1 }
            text.deleteCharacters(in: NSRange(location: 0, length: start))
        }

        // MARK: Helpers

        /// `aligned` is false for what keeps its own shape whatever HTML
        /// element it sits in: code, and the grid of a table.
        private func baseParagraph(indent: Int, aligned: Bool = true) -> NSMutableParagraphStyle {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineHeightMultiple = 1.47
            let inset = CGFloat(indent) * 26
            paragraph.firstLineHeadIndent = inset
            paragraph.headIndent = inset
            if aligned, let alignment = htmlAlignment { paragraph.alignment = alignment }
            return paragraph
        }

        private func newline() -> NSAttributedString {
            NSAttributedString(string: "\n")
        }

        private var codeBackground: NSColor {
            Prose.preBackground
        }

        private func monospace(size: CGFloat) -> NSFont {
            NSFont(name: theme.monospaceName, size: size)
                ?? .monospacedSystemFont(ofSize: size, weight: .regular)
        }

        private func monospaceBold(size: CGFloat) -> NSFont {
            NSFont(name: theme.monospaceName, size: size)?.adding(.bold)
                ?? .monospacedSystemFont(ofSize: size, weight: .bold)
        }

        private func resolve(_ destination: String) -> URL? {
            // A bare `#anchor` is an in-document jump. There is nowhere to jump
            // to in a preview, and resolving it would produce a link that opens
            // the file itself in an editor — worse than doing nothing.
            guard !destination.hasPrefix("#") else { return nil }
            if let url = URL(string: destination), url.scheme != nil { return url }
            guard let baseURL else { return nil }
            return URL(string: destination, relativeTo: baseURL)?.absoluteURL
        }

        /// Where a click on a link may go: the web, or a document or folder
        /// in the tree this file belongs to. The preview is handed files
        /// nobody has read yet, and one click on `[Documentation]` must not
        /// be able to run `install.command` or open another app's URL.
        private func linkTarget(_ destination: String) -> URL? {
            guard let url = resolve(destination) else { return nil }
            if let scheme = url.scheme?.lowercased(), MarkdownAttributedBuilder.webSchemes.contains(scheme) {
                return url
            }
            guard let file = confined(url),
                  let type = try? file.resourceValues(forKeys: [.contentTypeKey]).contentType,
                  type.conforms(to: .folder) || type.conforms(to: .image) || type.conforms(to: .pdf)
                    || (type.conforms(to: .text) && !type.conforms(to: .script))
            else { return nil }
            return file
        }

        /// `url` as a plain file URL with symlinks and `..` resolved, if that
        /// lands inside `fileRoot`.
        private func confined(_ url: URL) -> URL? {
            guard url.isFileURL, let fileRoot else { return nil }
            let file = URL(fileURLWithPath: url.path).resolvingSymlinksInPath().standardizedFileURL
            return file.path.hasPrefix(fileRoot) ? file : nil
        }

        func trimTrailingNewlines(_ output: NSMutableAttributedString) {
            while output.length > 0,
                  (output.string as NSString).substring(from: output.length - 1) == "\n" {
                output.deleteCharacters(in: NSRange(location: output.length - 1, length: 1))
            }
        }

        // MARK: Alerts

        static func alertLabel(_ text: String) -> (title: String, marker: String)? {
            let markers = ["[!NOTE]": "Note", "[!TIP]": "Tip", "[!IMPORTANT]": "Important",
                           "[!WARNING]": "Warning", "[!CAUTION]": "Caution"]
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            for (marker, title) in markers where trimmed.uppercased().hasPrefix(marker) {
                return (title, marker)
            }
            return nil
        }

        /// Rebuilds the alert paragraph without its `[!NOTE]` marker.
        ///
        /// Returns `nil` when the marker was the entire paragraph, so the caller
        /// can drop it outright instead of emitting an empty line.
        static func stripAlertMarker(_ paragraph: Paragraph) -> Paragraph? {
            guard let text = paragraph.child(at: 0) as? Markdown.Text,
                  let alert = alertLabel(text.string) else { return paragraph }
            var remainder = text.string.trimmingCharacters(in: .whitespaces)
            remainder = String(remainder.dropFirst(alert.marker.count))
            remainder = remainder.trimmingCharacters(in: .whitespacesAndNewlines)

            var children = Array(paragraph.children)
            if remainder.isEmpty {
                children.removeFirst()
            } else {
                children[0] = Markdown.Text(remainder)
            }
            let survivors = children.compactMap { $0 as? InlineMarkup }
            return survivors.isEmpty ? nil : Paragraph(survivors)
        }

        // MARK: Images

        /// An image in a line of text: the picture itself when it is a local
        /// file, its `🖼 name` placeholder otherwise. `width` and `height` are
        /// what an `<img>` asked for.
        private func image(source: String?, label: String, width: String? = nil, height: String? = nil,
                           style: InlineStyle) -> NSAttributedString {
            guard let attachment = imageAttachment(source: source) else {
                let name = label.isEmpty
                    ? (source.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "image")
                    : label
                var attributes = attributes(for: style.italic())
                attributes[.foregroundColor] = theme.secondary.nsColor
                return NSAttributedString(string: "🖼 \(name)", attributes: attributes)
            }
            var size = attachment.bounds.size
            if size.width > 0, size.height > 0 {
                let natural = size
                switch (MarkdownHTML.length(width, of: Self.maximumWidth),
                        MarkdownHTML.length(height, of: natural.height)) {
                case let (width?, height?): size = CGSize(width: width, height: height)
                case let (width?, nil): size = CGSize(width: width, height: natural.height * width / natural.width)
                case let (nil, height?): size = CGSize(width: natural.width * height / natural.height, height: height)
                case (nil, nil): break
                }
                size = Self.fit(size, within: Self.maximumWidth)
                size.height = min(size.height, Self.maximumImageHeight)
                attachment.bounds = CGRect(origin: .zero, size: size)
            }
            let run = NSMutableAttributedString(attachment: attachment)
            if let link = style.link {
                run.addAttributes([.link: link, .toolTip: link.absoluteString],
                                  range: NSRange(location: 0, length: run.length))
            }
            return run
        }

        /// A local image as an `NSTextAttachment`, or `nil` so the caller falls
        /// back to the `🖼 name` placeholder. Remote images stay placeholders:
        /// the sandbox has no network entitlement on purpose.
        private func imageAttachment(source: String?) -> NSTextAttachment? {
            guard let source, let url = resolve(source), let file = confined(url) else { return nil }
            let decoded: EPUBImages.Decoded?
            if let known = images[file.path] {
                decoded = known
            } else {
                decoded = loadImage(file)
                images[file.path] = .some(decoded)
            }
            guard let decoded else { return nil }
            let attachment = NSTextAttachment()
            attachment.image = decoded.image
            attachment.bounds = CGRect(origin: .zero, size: decoded.size)
            return attachment
        }

        /// Reads and decodes one image file, within the budgets above. Only
        /// a regular file with an image's extension is opened at all, and it
        /// is decoded by ImageIO straight to the size it is shown at rather
        /// than by whatever `NSImage` would make of its bytes.
        private func loadImage(_ file: URL) -> EPUBImages.Decoded? {
            guard imageCount < Self.maxImages,
                  let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .image),
                  let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize, size > 0,
                  size <= min(Self.maxImageBytes, Self.maxImageBytesTotal - imageBytes),
                  // No more than the size just checked, should the file grow.
                  let data = try? TextFileReader.head(of: file, count: size), !data.isEmpty
            else { return nil }
            imageCount += 1
            imageBytes += data.count
            guard let decoded = EPUBImages.decode(
                data, isVector: type.conforms(to: .svg),
                fitting: CGSize(width: Self.maximumWidth, height: Self.maximumImageHeight),
                usesDPI: true, pixelBudget: Self.maxImagePixelsTotal - imagePixels
            ) else { return nil }
            imagePixels += decoded.pixels
            return decoded
        }

        // MARK: Mermaid

        /// Renders a fenced `mermaid`/`mmd` block to an `NSTextAttachment`.
        ///
        /// `nil` on any failure — an unrecognised diagram type, a syntax
        /// mistake, or a layout that overflows MermaidKit's 4000 pt canvas
        /// guard — so the caller falls back to the plain syntax-highlighted
        /// block rather than showing a hole.
        private func mermaidAttachment(for source: String) -> NSTextAttachment? {
            guard let diagrams,
                  source.utf8.count <= Self.mermaidMaxSourceBytes,
                  mermaidSpent < Self.mermaidBudget
            else { return nil }
            let started = mermaidClock.now
            defer { mermaidSpent += mermaidClock.now - started }

            guard let rendered = MermaidRenderer.image(source: Self.normalise(source),
                                                       theme: diagrams),
                  let cg = rendered.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  // The raster backend leaves the canvas transparent — only the
                  // PDF and Linux paths fill it — so paint it in ourselves.
                  let opaque = Self.flatten(cg, over: diagrams.canvas)
            else { return nil }

            let pointSize = rendered.size
            let attachment = NSTextAttachment()
            attachment.image = NSImage(cgImage: opaque, size: pointSize)
            // A text attachment never scales itself down, so a wide flowchart
            // would simply be clipped at the right edge of the reading column.
            attachment.bounds = CGRect(origin: .zero,
                                       size: Self.fit(pointSize, within: Self.maximumWidth))
            return attachment
        }

        /// Repairs the three input forms MermaidKit's parser rejects outright.
        ///
        /// All three are ordinary in the wild, and one of them fails *silently*:
        ///
        /// * CRLF — `CharacterSet.whitespaces` excludes `\r`, so one Windows
        ///   line ending makes every diagram type come back nil.
        /// * a trailing `%% comment` — the line is not skipped, it is parsed,
        ///   and the edge plus both of its nodes vanish with no error at all.
        ///   (A comment on a line of its own is handled correctly upstream.)
        /// * a trailing `;` — `graph TD;` / `A-->B;`, the classic GitHub
        ///   spelling, returns nil.
        ///
        /// Tight arrows (`A-->B`) need no help here: MermaidKit looks for the
        /// connector as a substring instead of demanding spaces around it,
        /// which is exactly what the previous renderer got wrong.
        static func normalise(_ source: String) -> String {
            source
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { line -> String in
                    var text = String(line)
                    if !text.trimmingCharacters(in: .whitespaces).hasPrefix("%%"),
                       let comment = text.range(of: "%%") {
                        text = String(text[..<comment.lowerBound])
                    }
                    text = text.trimmingCharacters(in: .whitespaces)
                    while text.hasSuffix(";") {
                        text = String(text.dropLast()).trimmingCharacters(in: .whitespaces)
                    }
                    return text
                }
                .joined(separator: "\n")
        }

        /// Composites a bitmap over a solid colour, pixel for pixel.
        private static func flatten(_ image: CGImage, over colour: NSColor) -> CGImage? {
            let width = image.width
            let height = image.height
            guard width > 0, height > 0,
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                    data: nil,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  )
            else { return nil }

            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            context.setFillColor(colour.usingColorSpace(.sRGB)?.cgColor ?? NSColor.black.cgColor)
            context.fill(rect)
            context.interpolationQuality = .high
            context.draw(image, in: rect)
            return context.makeImage()
        }

        /// Widest a diagram may be: the preview's 820 pt minus its 28 pt insets,
        /// with a little slack so a rounded-up glyph advance cannot clip it.
        private static let maximumWidth: CGFloat = 750
        /// Tallest a local image is shown. A long page capture still fits;
        /// what it bounds is the bitmap one image may decode to.
        private static let maximumImageHeight: CGFloat = 10_000

        private static func fit(_ size: CGSize, within width: CGFloat) -> CGSize {
            guard size.width > width, size.width > 0 else { return size }
            return CGSize(width: width, height: size.height * width / size.width)
        }
    }

    // MARK: Diagram colours

    /// The Mermaid theme for a preview in `theme`, resolved against the
    /// appearance in force right now — which is why this half stays on the
    /// main actor while the diagrams themselves are drawn off it.
    @MainActor
    static func diagramTheme(for theme: Theme) -> DiagramTheme {
        // Build the diagram theme out of ours instead of naming one of
        // MermaidKit's presets. Two reasons: the diagram then sits on the
        // page rather than in a differently-coloured card, and — less
        // obviously — MermaidKit draws edge labels on a `canvas`-coloured
        // chip that masks the line running underneath, so a canvas that
        // does not match the page shows those chips as rectangles.
        // The diagram is rasterised once, so it cannot follow a later
        // appearance change the way dynamic text colours do. Resolve
        // everything against the appearance in force right now.
        let appearance = NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing()
        let resolve = { (colour: Theme.Color) in appearance.resolving(colour.nsColor) }
        return DiagramTheme(
            ink: resolve(theme.foreground),
            secondaryTextColor: resolve(theme.secondary),
            tertiaryTextColor: resolve(theme.secondary),
            canvas: resolve(theme.background),
            accent: resolve(theme.accent),
            hairline: resolve(theme.secondary.withAlpha(0.35)),
            prefersDark: appearance.isDark
        )
    }

    // MARK: Inline style

    /// The bit of state that has to survive nested emphasis.
    fileprivate struct InlineStyle {
        var size: CGFloat
        var weight: NSFont.Weight
        var color: NSColor
        var isItalic = false
        var isMono = false
        var isUnderlined = false
        var isStruck = false
        /// `<mark>`.
        var isMarked = false
        var baseline: CGFloat = 0
        /// Set inside an HTML `<a>`; a Markdown link adds its own.
        var link: URL?

        static func body(_ size: CGFloat) -> InlineStyle {
            InlineStyle(size: size, weight: .regular, color: Prose.body)
        }

        func italic() -> InlineStyle {
            var copy = self
            copy.isItalic = true
            return copy
        }

        func bolder() -> InlineStyle {
            var copy = self
            copy.weight = weight == .regular ? .semibold : .bold
            return copy
        }
    }
}
