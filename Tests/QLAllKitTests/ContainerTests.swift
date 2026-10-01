import AppKit
import Foundation
import Testing
@testable import QLAllKit

@Suite struct EPUBPathTests {

    @Test(arguments: [
        ("../Text/ch1.xhtml", "OEBPS/nav", "OEBPS/Text/ch1.xhtml"),
        ("./ch1.xhtml", "OEBPS", "OEBPS/ch1.xhtml"),
        ("ch1.xhtml", "", "ch1.xhtml"),
        ("../../../../etc/passwd", "OEBPS", "etc/passwd"),
        ("a//b/./c/../d.xhtml", "", "a/b/d.xhtml"),
        ("~/x.xhtml", "", "~/x.xhtml"),
    ])
    func resolvesRelativeHrefs(href: String, base: String, expected: String) {
        #expect(EPUBDocument.archivePath(href, relativeTo: base) == expected)
    }

    @Test func navigationLinksWithDotDotResolve() {
        let (path, fragment) = NavigationParser.resolve("../Text/ch%201.xhtml#s2", base: "OEBPS/nav")
        #expect(path == "OEBPS/Text/ch 1.xhtml")
        #expect(fragment == "s2")
    }
}

@Suite struct ArchiveTests {

    @Test func singleGzipListsItsOneFile() throws {
        let fixture = try Fixture()
        try fixture.file("notes.txt", String(repeating: "hello\n", count: 100))
        try fixture.run("/usr/bin/gzip", ["notes.txt"])

        let document = try ArchiveDocument(url: fixture.directory.appendingPathComponent("notes.txt.gz"))
        #expect(document.roots.map(\.name) == ["notes.txt"])
    }

    @Test func gzippedTarWithoutTarInTheNameStillLists() throws {
        let fixture = try Fixture()
        try fixture.file("pkg/a.txt", "a")
        try fixture.file("pkg/b.txt", "b")
        try fixture.run("/usr/bin/tar", ["-czf", "bundle.gz", "pkg"])

        let document = try ArchiveDocument(url: fixture.directory.appendingPathComponent("bundle.gz"))
        #expect(document.fileCount == 2)
    }

    @Test func zipTreeAndCounts() throws {
        let fixture = try Fixture()
        try fixture.file("pkg/src/main.c", "int main(){}")
        try fixture.file("pkg/README", "hi")
        try fixture.run("/usr/bin/zip", ["-qr", "pkg.zip", "pkg"])

        let document = try ArchiveDocument(url: fixture.directory.appendingPathComponent("pkg.zip"))
        #expect(document.fileCount == 2)
        #expect(document.roots.map(\.name) == ["pkg"])
        #expect(!document.isTruncated)
    }

    @Test func listingStopsAtTheLimit() throws {
        let fixture = try Fixture()
        for index in 0..<30 { try fixture.file("many/f\(index)", "") }
        try fixture.run("/usr/bin/tar", ["-cf", "many.tar", "many"])

        let listing = try LibArchive.list(at: fixture.directory.appendingPathComponent("many.tar"),
                                          limit: 10, deadline: .now + .seconds(10))
        #expect(listing.entries.count == 10)
        #expect(listing.isTruncated)
    }

    @Test func oversizedEntryIsTreatedAsMissing() throws {
        let fixture = try Fixture()
        try fixture.file("big.txt", String(repeating: "a", count: 100_000))
        try fixture.file("small.txt", "ok")
        try fixture.run("/usr/bin/zip", ["-q", "mixed.zip", "big.txt", "small.txt"])

        let found = try LibArchive.extract(at: fixture.directory.appendingPathComponent("mixed.zip"),
                                           paths: ["big.txt", "small.txt"], maxEntryBytes: 1_000)
        #expect(found["big.txt"] == nil)
        #expect(found["small.txt"] == Data("ok".utf8))
    }

    @Test func deepPathsAreBounded() throws {
        let fixture = try Fixture()
        let deep = (0..<100).map { _ in "d" }.joined(separator: "/")
        try fixture.file("\(deep)/leaf.txt", "x")
        try fixture.run("/usr/bin/tar", ["-cf", "deep.tar", "d"])

        let document = try ArchiveDocument(url: fixture.directory.appendingPathComponent("deep.tar"))
        var depth = 0
        var node = document.roots.first
        while let current = node, current.isDirectory {
            depth += 1
            node = current.children.first
        }
        #expect(depth <= ArchiveDocument.maxDepth)
    }
}

@MainActor
@Suite struct XHTMLBuilderTests {

    @Test func wellFormedXHTMLKeepsAnchors() {
        let xhtml = "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>One</p><h2 id=\"s2\">Two</h2></body></html>"
        let rendered = XHTMLAttributedBuilder.build(Data(xhtml.utf8), theme: .reading)
        #expect(rendered.text.string.contains("Two"))
        #expect(rendered.anchors["s2"] != nil)
    }

    @Test func htmlThatXMLParserRejectsStillRendersStyled() throws {
        // Mobipocket-style markup: unclosed <p>, bare <br>, &nbsp;, mbp: prefix.
        let html = "<html><body><p>Hello&nbsp;<b>world<p>second<br>line<mbp:pagebreak/><p id=\"c2\">end</body></html>"
        let rendered = XHTMLAttributedBuilder.build(Data(html.utf8), theme: .reading)
        let text = rendered.text.string
        // The builder collapses whitespace the way HTML does, &nbsp; included.
        #expect(text.contains("Hello world"))
        #expect(text.contains("second\nline"))
        #expect(rendered.anchors["c2"] != nil)
        let font = try #require(rendered.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        #expect(!font.isFixedPitch)
    }
}

@MainActor
@Suite struct EPUBReaderContentTests {

    private static let chapter = "OEBPS/text/c1.xhtml"

    /// A real, tiny PNG.
    private static func png(width: Int = 40, height: Int = 60) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }

    private func build(_ body: String, images: [String: Data] = [:], scale: CGFloat = 1) -> XHTMLAttributedBuilder.Rendered {
        let xhtml = """
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:xlink="http://www.w3.org/1999/xlink">\
            <body>\(body)</body></html>
            """
        return XHTMLAttributedBuilder.build(
            Data(xhtml.utf8), theme: .reading,
            context: .init(chapterPath: Self.chapter, images: images, textScale: scale))
    }

    private func attachments(in text: NSAttributedString) -> Int {
        var count = 0
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if value != nil { count += 1 }
        }
        return count
    }

    @Test func imagesResolveRelativeToTheChapter() {
        let images = ["OEBPS/img/a.png": Self.png()]
        let rendered = build("<p>Before</p><img src=\"../img/a.png\" alt=\"Figure\"/><p>After</p>", images: images)
        #expect(attachments(in: rendered.text) == 1)
        #expect(!rendered.text.string.contains("[Figure]"))
    }

    @Test func missingImageFallsBackToItsAltText() {
        let rendered = build("<img src=\"../img/gone.png\" alt=\"Figure 1\"/>")
        #expect(attachments(in: rendered.text) == 0)
        #expect(rendered.text.string.contains("[Figure 1]"))
    }

    @Test func svgWrappedCoverShowsItsImage() {
        let images = ["OEBPS/img/cover.png": Self.png()]
        let rendered = build("""
            <svg viewBox="0 0 40 60"><image width="40" height="60" xlink:href="../img/cover.png"/></svg><p>Text</p>
            """, images: images)
        #expect(attachments(in: rendered.text) == 1)
        #expect(rendered.text.string.contains("Text"))
    }

    @Test func linksInsideTheBookCarryATarget() throws {
        let rendered = build("""
            <p><a href="c2.xhtml#s3">next</a> <a href="#fn1">note</a> <a href="https://example.com/">web</a></p>
            """)
        let text = rendered.text
        let next = try #require(text.attribute(.link, at: 0, effectiveRange: nil) as? URL)
        let target = try #require(EPUBLink.target(of: next))
        #expect(target.path == "OEBPS/text/c2.xhtml")
        #expect(target.fragment == "s3")

        let noteIndex = (text.string as NSString).range(of: "note").location
        let note = try #require(text.attribute(.link, at: noteIndex, effectiveRange: nil) as? URL)
        #expect(EPUBLink.target(of: note)?.path == Self.chapter)
        #expect(EPUBLink.target(of: note)?.fragment == "fn1")

        let webIndex = (text.string as NSString).range(of: "web").location
        #expect(text.attribute(.link, at: webIndex, effectiveRange: nil) == nil)
    }

    @Test func tablesBecomeOnePictureAndKeepTheirAnchors() {
        let rendered = build("""
            <p>Intro</p><table id="t1"><tr><th>Name</th><th>Qty</th></tr>\
            <tr><td>Apple</td><td>3</td></tr><tr><td colspan="2">Total</td></tr></table><p>Outro</p>
            """)
        #expect(attachments(in: rendered.text) == 1)
        #expect(rendered.text.string.contains("Outro"))
        #expect(!rendered.text.string.contains("Apple"))
        #expect(rendered.anchors["t1"] != nil)
    }

    @Test func oneColumnLayoutTablesStayRunningText() {
        let rendered = build("<table><tr><td><p>The whole page lives in one cell.</p></td></tr></table>")
        #expect(attachments(in: rendered.text) == 0)
        #expect(rendered.text.string.contains("The whole page lives in one cell."))
    }

    @Test func textScaleScalesEveryFont() throws {
        func size(_ scale: CGFloat) throws -> CGFloat {
            let rendered = build("<p>Hello</p>", scale: scale)
            return try #require(rendered.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont).pointSize
        }
        #expect(try size(2) == (try size(1)) * 2)
    }

    @Test func epubKeepsItsImagesWithinTheBook() throws {
        let fixture = try Fixture()
        try fixture.file("book/mimetype", "application/epub+zip")
        try fixture.file("book/META-INF/container.xml", """
            <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0"><rootfiles>\
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
            """)
        try fixture.file("book/OEBPS/content.opf", """
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">\
            <dc:title>T</dc:title></metadata><manifest>\
            <item id="c1" href="text/c1.xhtml" media-type="application/xhtml+xml"/>\
            <item id="i1" href="img/a.png" media-type="image/png"/></manifest>\
            <spine><itemref idref="c1"/></spine></package>
            """)
        try fixture.file("book/OEBPS/text/c1.xhtml",
            "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>Hi</p><img src=\"../img/a.png\"/></body></html>")
        try fixture.file("book/OEBPS/img/a.png", Self.png())
        try fixture.run("/bin/sh", ["-c", "cd book && /usr/bin/zip -qX -0 ../t.epub mimetype && /usr/bin/zip -qXr ../t.epub META-INF OEBPS"])

        let document = try EPUBDocument(url: fixture.directory.appendingPathComponent("t.epub"))
        #expect(document.images["OEBPS/img/a.png"] != nil)
        #expect(document.documents["OEBPS/text/c1.xhtml"] != nil)
    }
}
