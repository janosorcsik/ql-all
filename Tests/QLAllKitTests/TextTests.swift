import CoreText
import Foundation
import Testing
@testable import QLAllKit

@Suite struct TextFileReaderTests {

    @Test func sizeFollowsSymlinks() throws {
        let fixture = try Fixture()
        let target = try fixture.file("big.txt", String(repeating: "x", count: 10_000))
        let link = fixture.directory.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        #expect(try TextFileReader.fileSize(of: link) == 10_000)
        #expect(throws: QLAllError.self) { try TextFileReader.data(at: link, limit: 1_000) }
    }

    @Test func tailIsBounded() throws {
        let fixture = try Fixture()
        let url = try fixture.file("log.txt", String(repeating: "a", count: 5_000))
        #expect(try TextFileReader.tail(of: url, count: 100).count == 100)
    }
}

@Suite struct CodeDocumentTests {

    @Test(arguments: [
        ("a\nb\nc", 3),
        ("a\r\nb\r\nc", 3),
        ("a\rb\rc", 3),
        ("a\r\nb\nc\rd", 4),
        ("a\n", 2),
        ("single", 1),
    ])
    func countsEveryLineEnding(text: String, expected: Int) {
        #expect(CodeDocument.countLines(text) == expected)
    }

    @Test func windowsFileReportsItsRealLineCount() throws {
        let fixture = try Fixture()
        let url = try fixture.file("win.c", "int a;\r\nint b;\r\nint c;\r\n")
        #expect(try CodeDocument(url: url).lineCount == 4)
    }

    @Test func binaryIsRejected() throws {
        let fixture = try Fixture()
        let url = try fixture.file("blob.bin", Data([0x00, 0x01, 0x02, 0xFF, 0x00]))
        #expect(throws: QLAllError.self) { try CodeDocument(url: url) }
    }

    @Test func binaryPlistBecomesXML() throws {
        let fixture = try Fixture()
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["key": "value"], format: .binary, options: 0)
        let url = try fixture.file("settings.plist", plist)
        #expect(try CodeDocument(url: url).text.contains("<key>key</key>"))
    }
}

@Suite struct TabularDocumentTests {

    private func parse(_ text: String, name: String = "t.csv") throws -> TabularDocument {
        let fixture = try Fixture()
        return try TabularDocument(url: try fixture.file(name, text))
    }

    @Test func quotedFieldsWithEmbeddedDelimitersAndNewlines() throws {
        let document = try parse("name,note\nAda,\"likes, commas\"\nBob,\"two\nlines\"\n")
        #expect(document.columns == ["name", "note"])
        #expect(document.rows.map(\.cells) == [["Ada", "likes, commas"], ["Bob", "two\nlines"]])
    }

    @Test func strayQuoteMidFieldIsData() throws {
        let document = try parse("size,item\n5\" floppy,disk\n3,box\n")
        #expect(document.rows.count == 2)
        #expect(document.rows[0].cells == ["5\" floppy", "disk"])
    }

    @Test func classicMacLineEndings() throws {
        let document = try parse("a,b\r1,2\r3,4\r")
        #expect(document.rows.count + (document.hasHeader ? 1 : 0) == 3)
    }

    @Test func columnsAndCellsAreCapped() throws {
        let wide = (0..<2_000).map { "c\($0)" }.joined(separator: ",")
        let long = String(repeating: "z", count: 10_000)
        let document = try parse("\(wide)\n\(long),x\n")
        #expect(document.columns.count == TabularDocument.columnLimit)
        let cell = try #require(document.rows.first?.cells.first)
        #expect(cell.count == TabularDocument.cellLimit + 1)
        #expect(cell.hasSuffix("…"))
    }

    @Test func delimiterTieIsStable() throws {
        // One comma, one semicolon: the comma wins every launch.
        let document = try parse("a,b;c\n1,2;3\n")
        #expect(document.columns.count == 2)
    }
}

@Suite struct MarkdownDocumentTests {

    @Test func frontMatterWithCRLF() {
        let (matter, body) = MarkdownDocument.splitFrontMatter("---\r\ntitle: x\r\n---\r\n# Hi\r\n")
        #expect(matter == "title: x")
        #expect(body.hasPrefix("# Hi"))
    }

    @Test func unterminatedFenceIsAThematicBreak() {
        let text = "---\n" + String(repeating: "line\n", count: 50_000)
        let (matter, body) = MarkdownDocument.splitFrontMatter(text)
        #expect(matter == nil)
        #expect(body == text)
    }
}

@Suite struct SyntaxHighlighterTests {

    private func kinds(_ text: String, file: String) throws -> [(String, TokenKind)] {
        let spec = try #require(Languages.spec(forFileNamed: file))
        let units = Array(text.utf16)
        return SyntaxHighlighter.tokenize(text, spec: spec).map {
            (String(decoding: units[$0.location..<($0.location + $0.length)], as: UTF16.self), $0.kind)
        }
    }

    @Test func luaBlockCommentSpansLines() throws {
        let tokens = try kinds("--[[ one\ntwo ]] x = 1", file: "a.lua")
        #expect(tokens.first?.0 == "--[[ one\ntwo ]]")
        #expect(tokens.first?.1 == .comment)
    }

    @Test func shellLengthIsNotAComment() throws {
        let tokens = try kinds("echo ${#arr[@]} $# # real comment", file: "a.sh")
        let comments = tokens.filter { $0.1 == .comment }.map(\.0)
        #expect(comments == ["# real comment"])
    }

    @Test func sqlTempTableIsNotAComment() throws {
        let tokens = try kinds("SELECT * FROM #temp -- note", file: "a.sql")
        #expect(tokens.contains { $0.0 == "#temp" && $0.1 == .special })
        #expect(tokens.filter { $0.1 == .comment }.map(\.0) == ["-- note"])
    }

    @Test func goModuleIsGoButOtherModFilesArePlain() {
        #expect(Languages.spec(forFileNamed: "go.mod")?.name == "Go")
        #expect(Languages.spec(forFileNamed: "Sort.mod") == nil)
    }
}

@Suite struct SafeNumberTests {

    @Test func saturation() {
        #expect(Int64.max.saturatingAdd(1) == .max)
        #expect(Int64.min.saturatingAdd(-1) == .min)
        #expect(Int64(clamping: 1e300) == .max)
        #expect(Int64(clamping: Double.nan) == nil)
    }

    @Test func implausibleTimesFormatSafely() {
        #expect(SubtitleDocument.timecode(1e300) == "0:00")
        #expect(SubtitleDocument.timecode(3_725) == "1:02:05")
    }
}

@Suite struct ThumbnailConcurrencyTests {

    @Test func widthFollowsCoresAndMemory() {
        let gb: UInt64 = 1 << 30
        #expect(ThumbnailHostProvider.concurrentRenders(performanceCores: 8, memoryBytes: 16 * gb) == 8)
        #expect(ThumbnailHostProvider.concurrentRenders(performanceCores: 4, memoryBytes: 16 * gb) == 4)
        #expect(ThumbnailHostProvider.concurrentRenders(performanceCores: 8, memoryBytes: 8 * gb) == 4)
        #expect(ThumbnailHostProvider.concurrentRenders(performanceCores: 16, memoryBytes: 64 * gb) == 8)
        #expect(ThumbnailHostProvider.concurrentRenders(performanceCores: 1, memoryBytes: 2 * gb) == 2)
    }
}

@Suite struct ThemeFontTests {

    /// The NFO theme names a font shipped inside the framework; if the
    /// resource is missing or unregistered, CoreText silently substitutes
    /// Helvetica and the art breaks.
    @Test func asciiArtFontIsTheBundledDOSFont() {
        let font = Theme.asciiArt.ctFont()
        #expect(CTFontCopyPostScriptName(font) as String == "MorePerfectDOSVGA")

        var glyph = CGGlyph()
        var block: UniChar = 0x2588  // █
        #expect(CTFontGetGlyphsForCharacters(font, &block, &glyph, 1))
        #expect(CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, nil, 1) == 9)
    }
}
