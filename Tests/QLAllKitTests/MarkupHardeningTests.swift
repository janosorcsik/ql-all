import AppKit
import Foundation
import ImageIO
import Markdown
import Testing
import UniformTypeIdentifiers
@testable import QLAllKit

// Hostile and awkward input for the Markdown, EPUB and Code groups. Every
// input here once crashed, hung, ran out of memory or rendered wrongly.
// Swift Testing runs these off the main thread, on a 512 KB stack, which is
// also where the previews now parse.

// MARK: - Helpers

private func attachmentCount(in text: NSAttributedString) -> Int {
    var count = 0
    text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
        if value != nil { count += 1 }
    }
    return count
}

private func linkTargets(in text: NSAttributedString) -> [String: URL] {
    var targets: [String: URL] = [:]
    text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
        if let url = value as? URL { targets[(text.string as NSString).substring(with: range)] = url }
    }
    return targets
}

/// A real, small grey PNG.
private func png(width: Int = 40, height: Int = 20) -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}

/// A PNG whose header claims `side` × `side` pixels, a few hundred bytes
/// long: the size is read from the header, and nothing here should get as
/// far as decoding it.
private func pngClaiming(side: UInt32) -> Data {
    var data = png()
    // Signature (8), chunk length (4), "IHDR" (4), then width and height.
    let dimensions = withUnsafeBytes(of: side.bigEndian) { Data($0) }
    data.replaceSubrange(16..<20, with: dimensions)
    data.replaceSubrange(20..<24, with: dimensions)
    var crc: UInt32 = 0xFFFF_FFFF
    for byte in data[12..<29] {
        crc ^= UInt32(byte)
        for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0xEDB8_8320 : 0) }
    }
    data.replaceSubrange(29..<33, with: withUnsafeBytes(of: (~crc).bigEndian) { Data($0) })
    return data
}

private func markdown(_ source: String, named name: String = "doc.md",
                      in fixture: Fixture) throws -> NSAttributedString {
    try MarkdownReaderView.content(of: try fixture.file(name, source), theme: .editor, diagrams: nil).text
}

private func xhtml(_ body: String) -> Data {
    Data("<html xmlns=\"http://www.w3.org/1999/xhtml\"><body>\(body)</body></html>".utf8)
}

// MARK: - Markdown: nesting

@Suite struct MarkdownNestingTests {

    private func nestedEmphasis(_ depth: Int) -> String {
        let open = (0..<depth).map { $0 % 2 == 0 ? "*a" : "_b" }.joined(separator: " ")
        let close = (0..<depth).reversed().map { $0 % 2 == 0 ? "a*" : "b_" }.joined(separator: " ")
        return open + " INNER " + close + "\n"
    }

    @Test func depthIsMeasuredOnTheRealTree() {
        #expect(MarkdownDocument.nestingDepth(of: "plain\n", stoppingPast: 64) == 3)
        #expect(MarkdownDocument.nestingDepth(of: "> > > deep\n", stoppingPast: 64) == 6)
        #expect(MarkdownDocument.nestingDepth(of: "- a\n  - b\n", stoppingPast: 64) == 7)
        // Gives up just past the limit instead of walking to the bottom.
        #expect(MarkdownDocument.nestingDepth(of: String(repeating: ">", count: 5_000) + " x\n",
                                              stoppingPast: 64) == 65)
    }

    /// Quotes, quotes and lists on one line, nested images, and lists
    /// nested by indentation, which cmark's own limit does not stop.
    private static let tooDeep: [String] = {
        let quotes: String = String(repeating: ">", count: 6_000) + " INNER\n"
        let quotedLists: String = String(repeating: "> - ", count: 2_000) + "INNER\n"
        let images: String = String(repeating: "![", count: 3_000) + "INNER"
            + String(repeating: "](a.png)", count: 3_000) + "\n"
        let lists: String = (0..<200).map { (level: Int) -> String in
            String(repeating: "  ", count: level) + "- INNER"
        }.joined(separator: "\n") + "\n"
        return [quotes, quotedLists, images, lists]
    }()

    @Test(arguments: tooDeep)
    func tooDeepIsShownAsSource(source: String) throws {
        let fixture = try Fixture()
        let document = try MarkdownDocument(url: try fixture.file("deep.md", source))
        #expect(document.isTooDeep)
        #expect(document.parsed().childCount == 1)
        #expect(document.parsed().child(at: 0) is CodeBlock)
        #expect(document.summary.contains("shown as source"))
        #expect(try markdown(source, in: fixture).string.contains("INNER"))
    }

    @Test func deeplyNestedEmphasisIsShownAsSource() throws {
        let fixture = try Fixture()
        let source = nestedEmphasis(5_000)
        #expect(try MarkdownDocument(url: try fixture.file("deep.md", source)).isTooDeep)
        #expect(try markdown(source, in: fixture).string.contains("INNER"))
    }

    @Test func nestingAnyoneWouldWriteStillRenders() throws {
        let fixture = try Fixture()
        let lists = (0..<20).map { String(repeating: "  ", count: $0) + "- level" }.joined(separator: "\n")
        for source in [String(repeating: ">", count: 40) + " INNER\n", nestedEmphasis(30), lists + "\n\nINNER\n"] {
            let document = try MarkdownDocument(url: try fixture.file("ok.md", source))
            #expect(!document.isTooDeep)
            let text = try markdown(source, in: fixture).string
            #expect(text.contains("INNER"))
            #expect(!text.contains(">>>"))
        }
    }

    @Test(arguments: [
        "> <i></i>\n>\n> #\n>\n> <i></i>\n",
        "> [](x)\n>\n> #\n>\n> [](y)\n",
        "intro\n\n> <i></i>\n>\n> #\n>\n> <i></i>\n",
        "> #\n",
        "> \n",
    ])
    func quoteWithNothingToShowDoesNotCrash(source: String) throws {
        let fixture = try Fixture()
        let text = try markdown(source, in: fixture)
        #expect(!text.string.contains("\u{201C}"))
    }

    @Test func quoteStillGetsItsCurlyQuotes() throws {
        let fixture = try Fixture()
        #expect(try markdown("> said\n", in: fixture).string == "\u{201C}said\u{201D}")
    }
}

// MARK: - Markdown: files a document may reach

@Suite struct MarkdownFileAccessTests {

    /// project/docs/README.md with images and links in and around it.
    private func project() throws -> (fixture: Fixture, document: URL) {
        let fixture = try Fixture()
        try fixture.file("a/b/project/docs/img/in.png", png())
        try fixture.file("a/b/project/assets/up1.png", png())
        try fixture.file("a/b/shared/up2.png", png())
        try fixture.file("a/far/up3.png", png())
        try fixture.file("a/b/project/docs/fake.png", "not an image")
        try fixture.file("a/b/project/docs/other.md", "# other")
        try fixture.file("a/b/project/docs/run.command", "#!/bin/sh\n")
        try fixture.file("a/b/project/docs/logo.svg",
                         "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"40\" height=\"20\"><rect width=\"40\" height=\"20\"/></svg>")
        try FileManager.default.createSymbolicLink(
            at: fixture.directory.appendingPathComponent("a/b/project/docs/img/escape.png"),
            withDestinationURL: fixture.directory.appendingPathComponent("a/far/up3.png"))
        return (fixture, fixture.directory.appendingPathComponent("a/b/project/docs/README.md"))
    }

    private func shown(_ reference: String, in project: (fixture: Fixture, document: URL)) throws -> Bool {
        try "x ![alt](\(reference))\n".write(to: project.document, atomically: true, encoding: .utf8)
        let text = try MarkdownReaderView.content(of: project.document, theme: .editor, diagrams: nil).text
        return attachmentCount(in: text) == 1
    }

    @Test func imagesInAndJustAboveTheFolderAreShown() throws {
        let project = try project()
        #expect(try shown("img/in.png", in: project))
        #expect(try shown("../assets/up1.png", in: project))
        #expect(try shown("../../shared/up2.png", in: project))
        #expect(try shown("logo.svg", in: project))
        #expect(try shown("img/in.png?raw=true", in: project))
    }

    @Test func imagesOutsideTheTreeAreNot() throws {
        let project = try project()
        let outside = project.fixture.directory.appendingPathComponent("a/far/up3.png")
        #expect(try !shown("../../../far/up3.png", in: project))
        #expect(try !shown(outside.path, in: project))
        #expect(try !shown(outside.absoluteString, in: project))
        // A symlink inside the tree that points out of it.
        #expect(try !shown("img/escape.png", in: project))
        #expect(try !shown("/dev/zero", in: project))
        #expect(try !shown("https://example.com/x.png", in: project))
    }

    @Test func onlyImagesAreOpenedAsImages() throws {
        let project = try project()
        #expect(try !shown("fake.png", in: project))
        #expect(try !shown("other.md", in: project))
        #expect(try !shown("img", in: project))
    }

    @Test func theRootNeverClimbsToAHomeFolderOrAVolume() {
        func root(_ path: String) -> String? { MarkdownAttributedBuilder.fileRoot(for: URL(fileURLWithPath: path)) }
        #expect(root("/Users/someone/Projects/app/docs/guide.md") == "/Users/someone/Projects/")
        #expect(root("/Users/someone/Downloads/app/README.md") == "/Users/someone/Downloads/")
        #expect(root("/Users/someone/Downloads/README.md") == "/Users/someone/Downloads/")
        #expect(root("/Users/someone/notes.md") == "/Users/someone/")
        #expect(root("/Volumes/Disk/project/README.md") == "/Volumes/Disk/project/")
        #expect(MarkdownAttributedBuilder.fileRoot(for: URL(string: "https://example.com/a.md")) == nil)
    }

    @Test func oversizedImageIsRefusedBeforeDecoding() throws {
        let fixture = try Fixture()
        try fixture.file("huge.png", pngClaiming(side: 30_000))
        try fixture.file("fine.png", png())
        let text = try markdown("![a](huge.png)\n\n![b](fine.png)\n", in: fixture)
        #expect(attachmentCount(in: text) == 1)
    }

    @Test func imageCountIsCapped() throws {
        let fixture = try Fixture()
        let image = png(width: 8, height: 8)
        var source = ""
        for index in 0..<120 {
            try fixture.file("i\(index).png", image)
            source += "![x](i\(index).png) "
        }
        // One file used many times is read once and does not use up the cap.
        source += "\n\n" + String(repeating: "![same](i0.png) ", count: 50)
        #expect(attachmentCount(in: try markdown(source, in: fixture)) == 150)
    }

    @Test func retinaImagesKeepTheirPointSize() throws {
        let plain = try #require(EPUBImages.decode(png(width: 400, height: 200), isVector: false,
                                                   fitting: CGSize(width: 750, height: 10_000), usesDPI: true))
        #expect(plain.size == CGSize(width: 400, height: 200))
        let wide = try #require(EPUBImages.decode(png(width: 3_000, height: 600), isVector: false,
                                                  fitting: CGSize(width: 750, height: 10_000), usesDPI: true))
        #expect(wide.size == CGSize(width: 750, height: 150))
        #expect(wide.pixels == 1_500 * 300)
    }

    @Test func onlyWebLinksAndNeighbouringDocumentsAreClickable() throws {
        let project = try project()
        try """
            [web](https://example.com) [mail](mailto:a@b.c) [md](other.md) [folder](img/) [picture](img/in.png)
            [script](run.command) [outside](../../../far/up3.png) [app](file:///Applications/Calculator.app)
            [prefs](x-apple.systempreferences:com.apple.preference.security) [js](javascript:alert(1))
            [missing](nope.md) [anchor](#top)
            """.write(to: project.document, atomically: true, encoding: .utf8)
        let text = try MarkdownReaderView.content(of: project.document, theme: .editor, diagrams: nil).text
        let targets = linkTargets(in: text)
        #expect(Set(targets.keys) == ["web", "mail", "md", "folder", "picture"])
        #expect(targets["web"]?.absoluteString == "https://example.com")
        #expect(targets["md"]?.lastPathComponent == "other.md")
    }
}

// MARK: - Markdown: rendering

@Suite struct MarkdownRenderingTests {

    /// Paragraph styles as the text view will see them, keyed by the
    /// paragraph's text.
    private func styles(_ source: String) throws -> [String: NSParagraphStyle] {
        let fixture = try Fixture()
        let storage = NSTextStorage(attributedString: try markdown(source, in: fixture))
        let string = storage.string as NSString
        var result: [String: NSParagraphStyle] = [:]
        var location = 0
        while location < string.length {
            let range = string.paragraphRange(for: NSRange(location: location, length: 0))
            let key = string.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            result[key] = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            location = NSMaxRange(range)
        }
        return result
    }

    @Test func inlineCodeIsAChipWithoutItsBackticks() throws {
        let fixture = try Fixture()
        let text = try markdown("Run `make build` now.\n", in: fixture)
        #expect(text.string == "Run make build now.")
        let code = (text.string as NSString).range(of: "make build")
        var run = NSRange()
        let chip = text.attribute(.qlInlineChip, at: code.location, longestEffectiveRange: &run,
                                  in: NSRange(location: 0, length: text.length))
        #expect(chip is NSColor)
        #expect(run == code)
        #expect((text.attribute(.font, at: code.location, effectiveRange: nil) as? NSFont)?.isFixedPitch == true)
        // The words on either side make room for the chip's padding.
        #expect(text.attribute(.kern, at: code.location - 1, effectiveRange: nil) != nil)
        #expect(text.attribute(.kern, at: NSMaxRange(code) - 1, effectiveRange: nil) != nil)
        #expect(text.attribute(.kern, at: code.location, effectiveRange: nil) == nil)
    }

    @Test func headingKeepsItsTopMarginAfterAParagraph() throws {
        let styles = try styles("para\n\n## Heading\n\nnext\n\n### Third\n")
        #expect(styles["Heading"]?.paragraphSpacingBefore == 32)
        // Straight after a heading the margin is suppressed, as in the CSS.
        #expect(styles["next"]?.paragraphSpacingBefore == 0)
        #expect(styles["Third"]?.paragraphSpacingBefore == 16)
    }

    @Test func listIsClosedWithTheParagraphGap() throws {
        let styles = try styles("- one\n- two\n\nafter\n")
        #expect(styles["•\tone"]?.paragraphSpacing == 8)
        #expect(styles["•\ttwo"]?.paragraphSpacing == 16)
    }

    @Test func codeBlockEndingAListKeepsItsOwnGap() throws {
        let styles = try styles("- item\n\n  ```\n  code\n  ```\n\nafter\n")
        #expect(styles["code"]?.paragraphSpacing == 36)
    }

    @Test func fencedCodeIsColouredAndIndented() throws {
        let fixture = try Fixture()
        let text = try markdown("```swift\nfunc a() {\n    let x = \"s\" // note\n}\n```\n", in: fixture)
        let string = text.string as NSString
        func colour(of word: String) -> NSColor? {
            text.attribute(.foregroundColor, at: string.range(of: word).location, effectiveRange: nil) as? NSColor
        }
        #expect(colour(of: "func") == CodePalette.adaptive.keyword)
        #expect(colour(of: "\"s\"") == CodePalette.adaptive.string)
        #expect(colour(of: "// note") == CodePalette.adaptive.comment)
        #expect(colour(of: "a()") == NSColor.labelColor)
        let first = text.attribute(.paragraphStyle, at: string.range(of: "func").location, effectiveRange: nil) as? NSParagraphStyle
        let indented = text.attribute(.paragraphStyle, at: string.range(of: "let").location, effectiveRange: nil) as? NSParagraphStyle
        #expect(try #require(indented).headIndent > (try #require(first)).headIndent)
    }

    @Test func largeFenceBuildsInLinearTime() throws {
        // 20,000 indented, highlighted lines. The old order of work was
        // quadratic and needed over a second for this; a hang would show here.
        let fixture = try Fixture()
        let line = "    let value = compute(\"string\", 42) // comment\n"
        let text = try markdown("```swift\n" + String(repeating: line, count: 20_000) + "```\n", in: fixture)
        #expect(text.length > 900_000)
    }

    @Test func tableTooLongForAPictureIsShownAsCode() throws {
        let fixture = try Fixture()
        let text = try markdown("| a | b |\n|---|---|\n" + String(repeating: "| 1 | 2 |\n", count: 2_050), in: fixture)
        #expect(!text.string.contains("\u{FFFC}"))
        #expect((text.attribute(.font, at: text.length - 2, effectiveRange: nil) as? NSFont)?.isFixedPitch == true)
    }
}

// MARK: - Markdown: HTML

@Suite struct MarkdownHTMLTests {

    private struct Paragraph {
        let text: String
        let style: NSParagraphStyle
        let font: NSFont?
    }

    /// The paragraphs of the rendered document, in order, blank ones left out.
    private func paragraphs(_ source: String, in fixture: Fixture) throws -> [Paragraph] {
        let text = try markdown(source, in: fixture)
        let string = text.string as NSString
        var result: [Paragraph] = []
        var location = 0
        while location < string.length {
            let range = string.paragraphRange(for: NSRange(location: location, length: 0))
            let content = string.substring(with: range).trimmingCharacters(in: .newlines)
            if !content.trimmingCharacters(in: .whitespaces).isEmpty,
               let style = text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle {
                result.append(Paragraph(text: content, style: style,
                                        font: text.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont))
            }
            location = NSMaxRange(range)
        }
        return result
    }

    private func paragraphs(_ source: String) throws -> [Paragraph] {
        try paragraphs(source, in: try Fixture())
    }

    private func attribute<T>(_ key: NSAttributedString.Key, of word: String, in text: NSAttributedString) -> T? {
        let range = (text.string as NSString).range(of: word)
        guard range.location != NSNotFound else { return nil }
        return text.attribute(key, at: range.location, effectiveRange: nil) as? T
    }

    // Tokens

    @Test func tagsTextAndEntitiesAreToldApart() {
        let tokens = MarkdownHTML.tokens("<P Align='center'>a &amp; b&nbsp;&#233;<br/></p><!-- gone -->")
        #expect(tokens == [
            .open(.init(name: "p", attributes: ["align": "center"])),
            .text("a & b\u{A0}é"),
            .open(.init(name: "br", attributes: [:])),
            .close("p"),
        ])
    }

    @Test func scriptAndStyleAreDropped() {
        let tokens = MarkdownHTML.tokens("a<script>alert('<b>')</script><style>p { color: red }</style>b")
        #expect(tokens == [.text("a"), .text("b")])
    }

    @Test func aLoneAngleBracketStaysText() {
        #expect(MarkdownHTML.tokens("1 < 2 and a<b") == [.text("1 < 2 and a<b")])
    }

    @Test func lengthsAndAlignment() {
        #expect(MarkdownHTML.length("200", of: 750) == 200)
        #expect(MarkdownHTML.length("120px", of: 750) == 120)
        #expect(MarkdownHTML.length("50%", of: 750) == 375)
        #expect(MarkdownHTML.length("auto", of: 750) == nil)
        #expect(MarkdownHTML.alignment(of: .init(name: "center", attributes: [:])) == .center)
        #expect(MarkdownHTML.alignment(of: .init(name: "div", attributes: ["style": "text-align: right;"])) == .right)
        #expect(MarkdownHTML.alignment(of: .init(name: "div", attributes: [:])) == nil)
    }

    // Inline

    @Test func inlineTagsStyleTheTextBetweenThem() throws {
        let fixture = try Fixture()
        let text = try markdown("Press <kbd>Cmd</kbd> for <b>bold</b>, <i>slanted</i>, <u>lined</u>, H<sub>2</sub>O and <a href=\"https://example.com\">site</a>.\n", in: fixture)
        #expect(text.string == "Press Cmd for bold, slanted, lined, H2O and site.")
        let key: NSFont? = attribute(.font, of: "Cmd", in: text)
        #expect(key?.isFixedPitch == true)
        let bold: NSFont? = attribute(.font, of: "bold", in: text)
        #expect(bold?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        let slanted: NSFont? = attribute(.font, of: "slanted", in: text)
        #expect(slanted?.fontDescriptor.symbolicTraits.contains(.italic) == true)
        let lined: Int? = attribute(.underlineStyle, of: "lined", in: text)
        #expect(lined == NSUnderlineStyle.single.rawValue)
        let lowered: NSNumber? = attribute(.baselineOffset, of: "2", in: text)
        #expect((lowered?.doubleValue ?? 0) < 0)
        #expect(linkTargets(in: text)["site"]?.absoluteString == "https://example.com")
    }

    @Test func unknownTagsGoAndTheirTextStays() throws {
        let fixture = try Fixture()
        let text = try markdown("a <blink>b</blink> <!-- hidden --> c &copy;\n", in: fixture)
        #expect(text.string == "a b c ©")
    }

    @Test func lineBreakTagBreaksTheLine() throws {
        let fixture = try Fixture()
        #expect(try markdown("one<br>two\n", in: fixture).string == "one\u{2028}two")
    }

    // Blocks

    @Test func centredParagraphWithAnImage() throws {
        let fixture = try Fixture()
        try fixture.file("logo.png", png(width: 400, height: 200))
        let source = "<p align=\"center\">\n  <img src=\"logo.png\" width=\"100\" alt=\"Logo\">\n</p>\n\nbody\n"
        let text = try markdown(source, in: fixture)
        var bounds: [CGRect] = []
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if let attachment = value as? NSTextAttachment { bounds.append(attachment.bounds) }
        }
        #expect(bounds.map(\.size) == [CGSize(width: 100, height: 50)])
        let first = text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        #expect(first?.alignment == .center)
        let body = try paragraphs(source, in: fixture).last
        #expect(body?.text == "body")
        #expect(body?.style.alignment == .natural)
    }

    @Test func missingImageLeavesItsName() throws {
        let fixture = try Fixture()
        let text = try markdown("<img src=\"https://img.shields.io/badge.svg\" alt=\"build passing\">\n", in: fixture)
        #expect(text.string.contains("build passing"))
        #expect(attachmentCount(in: text) == 0)
    }

    @Test func alignmentHoldsUntilTheContainerCloses() throws {
        let all = try paragraphs("<div align=\"center\">\n\n# Title\n\nwords *here*\n\n</div>\n\nafter\n")
        #expect(all.map(\.text) == ["Title", "words here", "after"])
        #expect(all.map(\.style.alignment) == [.center, .center, .natural])
    }

    @Test func headingTagIsAHeading() throws {
        let all = try paragraphs("<h1 align=\"center\">Big <em>name</em></h1>\n\ntext\n")
        #expect(all.map(\.text) == ["Big name", "text"])
        #expect(all.first?.font?.pointSize == 28)
        #expect(all.first?.style.alignment == .center)
        #expect(all.last?.font?.pointSize == 17)
    }

    @Test func detailsAreOpenAndIndented() throws {
        let all = try paragraphs("before\n\n<details>\n<summary>More <b>info</b></summary>\n\nhidden *text*\n\n- item\n\n</details>\n\nafter\n")
        #expect(all.map(\.text) == ["before", "▾ More info", "hidden text", "•\titem", "after"])
        #expect(all.map(\.style.firstLineHeadIndent) == [0, 0, 24, 24, 0])
    }

    @Test func detailsOnOneLine() throws {
        let all = try paragraphs("<details><summary>Title</summary>inside</details>\n\nafter\n")
        #expect(all.map(\.text) == ["▾ Title", "inside", "after"])
        #expect(all.map(\.style.firstLineHeadIndent) == [0, 24, 0])
    }

    @Test func listsGetMarkers() throws {
        let all = try paragraphs("<ul>\n<li>one</li>\n<li>two</li>\n</ul>\n\n<ol start=\"3\">\n<li>three\n<li>four\n</ol>\n")
        #expect(all.map(\.text) == ["•\tone", "•\ttwo", "3.\tthree", "4.\tfour"])
    }

    @Test func tableBecomesAPicture() throws {
        let fixture = try Fixture()
        let text = try markdown("<table>\n<tr><th>Key</th><th>Does</th></tr>\n<tr><td><kbd>Q</kbd></td><td>Quits</td></tr>\n</table>\n\nafter\n", in: fixture)
        #expect(attachmentCount(in: text) == 1)
        #expect(!text.string.contains("Quits"))
        #expect(text.string.hasSuffix("after"))
    }

    @Test func preformattedTextIsACodeBlock() throws {
        let fixture = try Fixture()
        let text = try markdown("<pre><code class=\"language-swift\">let a = 1\nlet b = 2\n</code></pre>\n", in: fixture)
        #expect(text.string.contains("let a = 1\nlet b = 2"))
        let font: NSFont? = attribute(.font, of: "let a", in: text)
        #expect(font?.isFixedPitch == true)
    }

    @Test func nothingOfTheMarkupIsLeftOnScreen() throws {
        let fixture = try Fixture()
        let source = """
        <p align="center">
          <a href="https://example.com"><img src="https://example.com/logo.png" alt="Logo" width="120"></a>
        </p>
        <h3 align="center">Project</h3>
        <p align="center">
          <a href="#install">Install</a> •
          <a href="#use">Use</a>
        </p>

        ---

        <details open>
        <summary><strong>Contents</strong></summary>

        1. [Install](#install)

        </details>

        """
        let text = try markdown(source, in: fixture)
        #expect(!text.string.contains("<"))
        #expect(!text.string.contains(">"))
        #expect(text.string.contains("Install • Use"))
        #expect(text.string.contains("▾ Contents"))
    }

    // Hostile input

    @Test func unclosedTagsByTheThousandStayCheap() throws {
        let fixture = try Fixture()
        let inline = try markdown("x " + String(repeating: "<b><i>", count: 50_000) + "y\n", in: fixture)
        #expect(inline.string == "x y")
        let blocks = try markdown(String(repeating: "<div><details><ul><li>", count: 25_000) + "y\n", in: fixture)
        #expect(blocks.string.contains("y"))
        let broken = try markdown(String(repeating: "<a ", count: 100_000) + "\n", in: fixture)
        #expect(broken.length > 0)
    }

    @Test func hugeTableOfTagsStaysCheap() throws {
        let fixture = try Fixture()
        let text = try markdown("<table>\n" + String(repeating: "<tr><td>a</td><td>b</td></tr>\n", count: 20_000) + "</table>\n", in: fixture)
        #expect(text.length > 0)
    }
}

// MARK: - EPUB

@Suite struct XHTMLHardeningTests {

    @Test func namedEntitiesSurviveAnXHTMLDoctype() {
        let chapter = """
            <?xml version="1.0" encoding="utf-8"?>
            <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">
            <html xmlns="http://www.w3.org/1999/xhtml"><body><p id="p1">caf&eacute;&nbsp;au&mdash;lait &amp; more</p></body></html>
            """
        let rendered = XHTMLAttributedBuilder.build(Data(chapter.utf8), theme: .editor)
        #expect(rendered.text.string.contains("café au—lait & more"))
        #expect(rendered.anchors["p1"] != nil)
    }

    @Test func blankPageIsBlank() {
        let page = """
            <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Blank</title>\
            <style>body { margin: 0 }</style></head><body><div/></body></html>
            """
        #expect(XHTMLAttributedBuilder.build(Data(page.utf8), theme: .editor).text.length == 0)
    }

    @Test func definitionListsAndCaptionsBreakLines() {
        let rendered = XHTMLAttributedBuilder.build(
            xhtml("<p>Intro</p><dl><dt>Term</dt><dd>Meaning</dd></dl><figure><figcaption>Caption</figcaption></figure>after"),
            theme: .editor)
        #expect(rendered.text.string == "Intro\n\nTerm\nMeaning\n\nCaption\n\nafter")
    }

    @Test func colspanDoesNotMultiplyTheOutput() {
        let cells = String(repeating: "<td colspan=\"50\"/>", count: 5_000)
        let rows = String(repeating: "<tr><td colspan=\"50\">a</td><td colspan=\"50\">b</td></tr>", count: 500)
        #expect(XHTMLAttributedBuilder.build(xhtml("<table><tr>\(cells)</tr></table>"), theme: .editor).text.length == 0)
        #expect(XHTMLAttributedBuilder.build(xhtml("<table>\(rows)</table>"), theme: .editor).text.length < 5_000)
    }

    @Test func aVeryWideRowKeepsItsWords() {
        let row = (0..<200).map { "<td>c\($0)</td>" }.joined()
        let text = XHTMLAttributedBuilder.build(xhtml("<table><tr>\(row)</tr></table>"), theme: .editor).text.string
        #expect((0..<200).allSatisfy { text.contains("c\($0)") })
    }

    @Test func tablePicturesAreCappedPerChapter() {
        let tables = String(repeating: "<table><tr><td>a</td><td>b</td></tr></table>", count: 300)
        let rendered = XHTMLAttributedBuilder.build(xhtml(tables), theme: .editor)
        #expect(attachmentCount(in: rendered.text) == 100)
    }

    @Test(arguments: ["<div>", "<ul><li>", "<table><tr><td>", "<b>"])
    func deepNestingFinishes(open: String) {
        // 20,000 levels: `XMLParser` has no depth limit, and every run of
        // text used to walk every open element.
        let close = open.split(separator: "<").reversed().map { "</" + $0 }.joined()
        let body = String(repeating: open, count: 20_000) + "INNER" + String(repeating: close, count: 20_000)
        #expect(XHTMLAttributedBuilder.build(xhtml(body), theme: .editor).text.string.contains("INNER"))
        // The same, unclosed, through the HTML parser, which stops at its
        // own depth limit: what matters is that it comes back.
        let broken = Data(("<html><body>" + String(repeating: open, count: 20_000) + "INNER&nbsp;").utf8)
        _ = XHTMLAttributedBuilder.build(broken, theme: .editor)
    }

    @Test func imageOverThePixelCapIsNotDecoded() {
        let huge = pngClaiming(side: 30_000)
        #expect(EPUBImages.decode(huge, isVector: false, fitting: CGSize(width: 640, height: 800)) == nil)
        let rendered = XHTMLAttributedBuilder.build(
            xhtml("<img src=\"a.png\" alt=\"Figure\"/><img src=\"b.png\"/>"), theme: .editor,
            context: .init(chapterPath: "c.xhtml", images: ["a.png": huge, "b.png": png()]))
        #expect(attachmentCount(in: rendered.text) == 1)
        #expect(rendered.text.string.contains("[Figure]"))
        // The Mobipocket cover goes through the same decoder.
        #expect(EPUBImages.decode(huge, isVector: false, fitting: CGSize(width: 96, height: 128)) == nil)
    }

    @Test func svgIsStillShownWhateverItIsCalled() {
        let svg = Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"40\" height=\"20\"><rect width=\"40\" height=\"20\"/></svg>".utf8)
        let rendered = XHTMLAttributedBuilder.build(
            xhtml("<img src=\"a.svg\"/><img src=\"b.xml\"/><img src=\"c.png\"/>"), theme: .editor,
            context: .init(chapterPath: "c.xhtml", images: ["a.svg": svg, "b.xml": svg, "c.png": Data("junk".utf8)]))
        #expect(attachmentCount(in: rendered.text) == 2)
    }
}

@Suite struct EPUBDocumentHardeningTests {

    @Test func pageListIsNotPartOfTheTableOfContents() {
        let ncx = """
            <?xml version="1.0"?><ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
            <docTitle><text>Book</text></docTitle><navMap>
            <navPoint id="a"><navLabel><text>One</text></navLabel><content src="c1.xhtml"/>
              <navPoint id="b"><navLabel><text>One point one</text></navLabel><content src="c1.xhtml#s"/></navPoint>
            </navPoint>
            <navPoint id="c"><navLabel><text>Two</text></navLabel><content src="c2.xhtml"/></navPoint>
            </navMap><pageList>
            <pageTarget id="p1"><navLabel><text>1</text></navLabel><content src="c1.xhtml#p1"/></pageTarget>
            <pageTarget id="p2"><navLabel><text>2</text></navLabel><content src="c2.xhtml#p2"/></pageTarget>
            </pageList></ncx>
            """
        let chapters = NavigationParser.parseNCX(Data(ncx.utf8), base: "OEBPS")
        #expect(chapters.map(\.title) == ["One", "One point one", "Two"])
        #expect(chapters.map(\.depth) == [0, 1, 0])
    }

    /// A one-chapter book, optionally with an `encryption.xml`.
    private func book(encrypting encrypted: String?) throws -> (Fixture, URL) {
        let fixture = try Fixture()
        try fixture.file("book/mimetype", "application/epub+zip")
        try fixture.file("book/META-INF/container.xml", """
            <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0"><rootfiles>\
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
            """)
        try fixture.file("book/OEBPS/content.opf", """
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">\
            <dc:title>T</dc:title></metadata><manifest>\
            <item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/></manifest>\
            <spine><itemref idref="c1"/></spine></package>
            """)
        try fixture.file("book/OEBPS/c1.xhtml", String(decoding: xhtml("<p>Hi</p>"), as: UTF8.self))
        if let encrypted {
            try fixture.file("book/META-INF/encryption.xml", """
                <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" \
                xmlns:enc="http://www.w3.org/2001/04/xmlenc#"><enc:EncryptedData><enc:CipherData>\
                <enc:CipherReference URI="\(encrypted)"/></enc:CipherData></enc:EncryptedData></encryption>
                """)
        }
        try fixture.run("/bin/sh", ["-c", "cd book && /usr/bin/zip -qX -0 ../t.epub mimetype && /usr/bin/zip -qXr ../t.epub META-INF OEBPS"])
        return (fixture, fixture.directory.appendingPathComponent("t.epub"))
    }

    @Test func bookWithEncryptedTextIsRefusedWithAReason() throws {
        let (fixture, url) = try book(encrypting: "OEBPS/c1.xhtml")
        _ = fixture
        #expect(throws: QLAllError.self) { try EPUBDocument(url: url) }
    }

    @Test func obfuscatedFontsDoNotMakeABookUnreadable() throws {
        let (fixture, url) = try book(encrypting: "OEBPS/fonts/a.otf")
        _ = fixture
        #expect(try EPUBDocument(url: url).documents["OEBPS/c1.xhtml"] != nil)
    }

    @Test func openingBuildsTheFirstPageOffTheMainActor() throws {
        let (fixture, url) = try book(encrypting: nil)
        _ = fixture
        let opening = EPUBReaderView.opening(of: try EPUBDocument(url: url), theme: .editor, textScale: 1)
        #expect(opening.path == "OEBPS/c1.xhtml")
        #expect(opening.rendered?.text.string.contains("Hi") == true)
    }
}

// MARK: - Code

@Suite struct CodeWindowTests {

    @Test func minifiedFileKeepsMoreThanItsLicenceLine() throws {
        let fixture = try Fixture()
        let source = "/*! lib | MIT */\n" + String(repeating: "var a=function(b){return b+1};", count: 20_000)
        let document = try CodeDocument(url: try fixture.file("bundle.min.js", source))
        #expect(document.isTruncated)
        #expect(document.wrapsLongLines)
        #expect(document.text.hasPrefix("/*! lib | MIT */\nvar a=function"))
        #expect(document.text.hasSuffix("more characters on this line)"))
        #expect(document.lineCount == 2)
    }

    @Test func logEndingInOneHugeLineStillPreviews() throws {
        let fixture = try Fixture()
        let source = "2026-01-01 00:00:00 INFO start\n" + String(repeating: "x", count: 600_000) + "\n"
        let document = try CodeDocument(url: try fixture.file("big.log", source))
        #expect(document.text.hasPrefix("xxx"))
    }

    @Test func ordinaryWindowStillEndsOnAWholeLine() throws {
        let fixture = try Fixture()
        let line = "let value = compute(\"string\", 42)\n"
        let head = try CodeDocument(url: try fixture.file("big.swift", String(repeating: line, count: 20_000)))
        #expect(head.text.hasSuffix("42)"))
        #expect(!head.wrapsLongLines)
        let tail = try CodeDocument(url: try fixture.file("big.log", String(repeating: line, count: 20_000)))
        #expect(tail.text.hasPrefix("let value"))
    }

    @Test func raggedEdgesOnlyMoveToANearbyLineBreak() {
        let near = Data(("a\n" + String(repeating: "b", count: 100)).utf8)
        #expect(CodeDocument.trimmingRaggedEnd(near) == Data("a".utf8))
        let far = Data(("a\n" + String(repeating: "b", count: 10_000)).utf8)
        #expect(CodeDocument.trimmingRaggedEnd(far) == far)
        // No line break near the end, and the last character cut in half.
        let split = Data(String(repeating: "é", count: 5_000).utf8).dropLast()
        #expect(String(data: CodeDocument.trimmingRaggedEnd(split), encoding: .utf8)?.count == 4_999)
        #expect(CodeDocument.trimmingRaggedStart(Data((String(repeating: "b", count: 100) + "\nrest").utf8))
                == Data("rest".utf8))
        let farStart = Data((String(repeating: "b", count: 10_000) + "\nrest").utf8)
        #expect(CodeDocument.trimmingRaggedStart(farStart) == farStart)
    }

    @Test func longLinesAreCutAndSaySo() {
        let long = String(repeating: "x", count: 30_000)
        let (text, longest) = CodeDocument.shorteningLongLines("first\r\n\(long)\r\nlast")
        #expect(text.hasPrefix("first\r\n" + String(repeating: "x", count: 20_000) + " … (10"))
        #expect(text.hasSuffix("more characters on this line)\r\nlast"))
        #expect(longest == 20_000)
        let untouched = CodeDocument.shorteningLongLines("short\nlines\n")
        #expect(untouched.text == "short\nlines\n")
        #expect(untouched.longest == 5)
    }

    @Test func fileOfAnySizeIsReadThroughTheWindow() throws {
        // 3 GB, sparse: only the last megabyte exists on disk.
        let fixture = try Fixture()
        let url = try fixture.file("huge.log", "")
        let handle = try FileHandle(forWritingTo: url)
        try handle.seek(toOffset: 3_000_000_000)
        try handle.write(contentsOf: Data(String(repeating: "2026-01-01 00:00:00 ERROR the end\n", count: 30_000).utf8))
        try handle.close()
        let document = try CodeDocument(url: url)
        #expect(document.isTruncated)
        #expect(document.text.hasSuffix("ERROR the end\n"))
    }
}

@Suite struct CodeExpansionTests {

    @Test func binaryPlistThatExpandsIsNotConverted() throws {
        // One megabyte string, referenced 200 times: 201 nodes, 200 MB of XML.
        let fixture = try Fixture()
        let string = String(repeating: "A", count: 1_000_000)
        let plist = try PropertyListSerialization.data(
            fromPropertyList: [String](repeating: string, count: 200), format: .binary, options: 0)
        #expect(plist.count < 2_000_000)
        #expect(throws: QLAllError.self) { try CodeDocument(url: try fixture.file("bomb.plist", plist)) }
    }

    @Test func ordinaryBinaryPlistStillBecomesXML() throws {
        let fixture = try Fixture()
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["list": [String](repeating: "an item", count: 5_000), "blob": Data(count: 100_000)] as [String: Any],
            format: .binary, options: 0)
        #expect(try CodeDocument(url: try fixture.file("ok.plist", plist)).text.contains("<key>list</key>"))
    }

    @Test func bracketLinesDoNotStallTheLogHighlighter() {
        // 256 KB of lines that open a bracket and never close it: minutes,
        // with the old pattern.
        #expect(LogHighlighter.highlight(String(repeating: "[\n", count: 128 * 1024)).isEmpty)
    }

    @Test func teamCityLevelsAreStillFound() {
        let text = "[03:14:15]W: careful\n[03:14:16]E : broken\n"
        let levels = LogHighlighter.highlight(text).filter { $0.level != nil }.map {
            (text as NSString).substring(with: NSRange(location: $0.location, length: $0.length))
        }
        #expect(levels == ["W", "E"])
    }
}
