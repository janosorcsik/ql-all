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
