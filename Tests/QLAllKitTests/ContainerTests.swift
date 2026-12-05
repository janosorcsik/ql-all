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
        ("../Text/ch%201.xhtml", "OEBPS/nav", "OEBPS/Text/ch 1.xhtml"),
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

/// The three ways the books at hand write a note and the link to it.
@MainActor
@Suite struct EPUBNoteTests {

    private func build(_ body: String) -> XHTMLAttributedBuilder.Rendered {
        let xhtml = """
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">\
            <body>\(body)</body></html>
            """
        return XHTMLAttributedBuilder.build(
            Data(xhtml.utf8), theme: .reading,
            context: .init(chapterPath: "OEBPS/notes.xhtml", images: [:], textScale: 1))
    }

    private func role(of needle: String, in rendered: XHTMLAttributedBuilder.Rendered) -> String? {
        let range = (rendered.text.string as NSString).range(of: needle)
        guard range.location != NSNotFound else { return nil }
        return rendered.text.attribute(XHTMLAttributedBuilder.linkRoleKey, at: range.location,
                                       effectiveRange: nil) as? String
    }

    @Test func referencesAndBacklinksAreMarked() {
        let rendered = build("""
            <p>A claim.<a href="notes.xhtml#note_1" id="back_1" role="doc-noteref">[1]</a> \
            Another.<a href="#fn" epub:type="noteref">*</a> <a href="c2.xhtml#top">Onwards</a></p>
            <p><a href="c1.xhtml#back_1" role="doc-backlink">RETURN</a></p>
            """)
        #expect(role(of: "[1]", in: rendered) == "noteReference")
        #expect(role(of: "*", in: rendered) == "noteReference")
        #expect(role(of: "RETURN", in: rendered) == "backlink")
        #expect(role(of: "Onwards", in: rendered) == nil)
    }

    @Test func endnoteInAListLosesItsWayBack() throws {
        let rendered = build("""
            <ol class="endnotes"><li class="en" id="note_1"><p class="en">Dan P. McAdams, The Stories We Live By.</p>\
            <p class="link_to_text"><a href="c1.xhtml#back_1" role="doc-backlink">BACK TO NOTE REFERENCE 1</a></p></li>\
            <li class="en" id="note_2"><p class="en">Another source entirely.</p></li></ol>
            """)
        let note = try #require(EPUBNote.text(for: "note_1", in: rendered, declared: true))
        #expect(note.string == "Dan P. McAdams, The Stories We Live By.")
        #expect(note.attribute(.link, at: 0, effectiveRange: nil) == nil)
    }

    @Test func footnoteInTheChapterItself() throws {
        let rendered = build("""
            <p>The text of the chapter, which runs on for a while.</p>
            <div class="footnote" epub:type="footnote" id="footnote-000" role="doc-footnote"><p class="fn">\
            <a href="c1.xhtml#footnote-000-backlink" role="doc-backlink">*</a> Eagle-eyed readers will notice.</p></div>
            <p>More of the chapter.</p>
            """)
        let note = try #require(EPUBNote.text(for: "footnote-000", in: rendered, declared: true))
        #expect(note.string == "Eagle-eyed readers will notice.")
    }

    @Test func noteWhoseIdSitsOnItsNumber() throws {
        let rendered = build("""
            <dl><dt class="footnote-number"><a id="FOOTNOTE-4" href="c1.xhtml#FNPTR-4">[4]</a></dt>\
            <dd><p id="d24e946">See, for example, a good book.</p><p>It has a second paragraph.</p></dd>\
            <dt class="footnote-number"><a id="FOOTNOTE-5" href="c1.xhtml#FNPTR-5">[5]</a></dt>\
            <dd><p>The next note.</p></dd></dl>
            """)
        let note = try #require(EPUBNote.text(for: "FOOTNOTE-4", in: rendered, declared: false))
        #expect(note.string.contains("See, for example, a good book."))
        #expect(note.string.contains("It has a second paragraph."))
        #expect(!note.string.contains("The next note."))
        #expect(note.string.hasPrefix("See"))

        let last = try #require(EPUBNote.text(for: "FOOTNOTE-5", in: rendered, declared: false))
        #expect(last.string == "The next note.")
    }

    /// The note's number is a link back to the text, run straight into the
    /// first word.
    @Test func noteLosesItsOwnNumber() throws {
        let rendered = build("""
            <p id="a2DZ"><a href="c1.xhtml#a2E3">1</a>There exist languages that do this.</p>
            <p><a href="c1.xhtml#ref2" id="ftnt2">[2]</a> Turns out it is true.</p>
            <p id="n3">1984 is a novel.</p>
            """)
        #expect(EPUBNote.text(for: "a2DZ", in: rendered, declared: false)?.string
                == "There exist languages that do this.")
        #expect(EPUBNote.text(for: "ftnt2", in: rendered, declared: false)?.string == "Turns out it is true.")
        #expect(EPUBNote.text(for: "n3", in: rendered, declared: false)?.string == "1984 is a novel.")
    }

    /// An index entry's `145` looks like a note number and points at the
    /// top of a printed page.
    @Test func pageNumbersInAnIndexAreNotNotes() {
        let rendered = build("""
            <p><span epub:type="pagebreak" id="p-145" role="doc-pagebreak" title="145"/>The page opens here.</p>
            <p><span aria-label="184" role="doc-pagebreak" id="break184"/>Another page.</p>
            <p id="page_12">A page nobody marked as one.</p>
            """)
        #expect(rendered.pageBreaks == ["p-145", "break184"])
        #expect(EPUBNote.text(for: "p-145", in: rendered, declared: false) == nil)
        #expect(EPUBNote.text(for: "break184", in: rendered, declared: false) == nil)
        #expect(EPUBNote.text(for: "page_12", in: rendered, declared: false) == nil)
        for id in ["page_145", "page184", "pg12", "PageBreak-7", "page-xiv"] {
            #expect(EPUBNote.looksLikePageID(id), "\(id)")
        }
        for id in ["footnote-4", "pages", "page", "note_1", "pgf"] {
            #expect(!EPUBNote.looksLikePageID(id), "\(id)")
        }
    }

    /// The `[4]` beside a note leads back into the text. Its target is in
    /// the middle of a sentence, and that is no note.
    @Test func unmarkedLinkBackIntoTheTextIsNotANote() {
        let rendered = build("""
            <p>Tracer bullets work because they operate in the same environment\
            <sup><a class="footnote" id="FNPTR-4" href="notes.xhtml#FOOTNOTE-4">[4]</a></sup> as the real ones.</p>
            """)
        #expect(EPUBNote.text(for: "FNPTR-4", in: rendered, declared: false) == nil)
        #expect(EPUBNote.text(for: "nowhere", in: rendered, declared: true) == nil)
    }

    @Test func longNoteIsCut() throws {
        let words = String(repeating: "word ", count: 1000)
        let rendered = build("<aside id=\"n1\" epub:type=\"footnote\"><p>\(words)</p></aside>")
        let note = try #require(EPUBNote.text(for: "n1", in: rendered, declared: true))
        #expect(note.length <= EPUBNote.maxLength + 1)
        #expect(note.string.hasSuffix("\u{2026}"))
    }

    @Test func markersAndTitles() {
        for label in ["1", "[12]", "(3)", "*", "\u{2020}", "a", " [4] "] {
            #expect(EPUBNote.looksLikeMarker(label), "\(label)")
        }
        for label in ["Chapter 2", "see page 40", "12345", "A", "", "[]"] {
            #expect(!EPUBNote.looksLikeMarker(label), "\(label)")
        }
        #expect(EPUBNote.title(for: "[12]") == "Note 12")
        #expect(EPUBNote.title(for: "*") == "Note")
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

// MARK: - What the panel says when a file can't be shown

@Suite struct PreviewProblemTests {
    private struct Foreign: LocalizedError {
        var errorDescription: String? { "the disk went away" }
    }

    @Test func emptyFilesAreCalledEmptyNotUnreadable() {
        let archive = PreviewProblem(group: .archive, error: QLAllError.empty)
        #expect(archive.title == "This archive is empty")
        #expect(archive.detail == "It holds no files or folders.")
        #expect(archive.symbol == "tray")
        #expect(PreviewProblem(group: .torrent, error: QLAllError.empty).detail == "It lists no files.")
    }

    @Test func tooLargeSaysHowLarge() {
        let problem = PreviewProblem(group: .epub,
                                     error: QLAllError.fileTooLarge(actual: 900_000_000, limit: 512_000_000))
        #expect(problem.title == "This book is too large to preview")
        #expect(problem.detail.contains(Human.bytes(900_000_000)))
        #expect(problem.detail.contains(Human.bytes(512_000_000)))
    }

    @Test func lockedFilesNameTheirLock() {
        let book = PreviewProblem(group: .epub, error: QLAllError.protected("Adobe DRM"))
        #expect(book.title == "This book is copy-protected")
        #expect(book.detail == "Its text is encrypted with Adobe DRM, so there is nothing readable to show.")
        #expect(book.symbol == "lock")

        let unnamed = PreviewProblem(group: .epub, error: QLAllError.protected(nil))
        #expect(unnamed.detail == "Its text is encrypted, so there is nothing readable to show.")

        let archive = PreviewProblem(group: .archive, error: QLAllError.protected(nil))
        #expect(archive.title == "This archive is password-protected")
    }

    @Test func unsupportedSaysWhatIsInTheWay() {
        let problem = PreviewProblem(group: .archive, error: QLAllError.unsupported("zstd compression"))
        #expect(problem.title == "Can't preview this archive")
        #expect(problem.detail == "It uses zstd compression, which this preview doesn't read.")
    }

    @Test func damageIsExplainedWithoutTheParsersPrefix() {
        let torrent = PreviewProblem(group: .torrent,
                                     error: QLAllError.malformed("The torrent is missing its info dictionary."))
        #expect(torrent.title == "This torrent file seems to be damaged")
        #expect(torrent.detail == "The torrent is missing its info dictionary.")

        let book = PreviewProblem(group: .epub,
                                  error: QLAllError.malformed("EPUB: the package has an empty spine"))
        #expect(book.detail == "The package has an empty spine.")

        let archive = PreviewProblem(group: .archive,
                                     error: QLAllError.malformed("libarchive: Unrecognized archive format"))
        #expect(archive.detail == "It doesn't look like any archive format this preview knows.")
        #expect(archive.symbol == "exclamationmark.triangle")

        let notZip = PreviewProblem(group: .epub,
                                    error: QLAllError.malformed("libarchive: Unrecognized archive format"))
        #expect(notZip.detail == "It isn't the ZIP archive an EPUB should be.")
    }

    @Test func runningOutOfTimeIsNotDamage() {
        let problem = PreviewProblem(group: .epub,
                                     error: QLAllError.malformed("EPUB: the archive took too long to read"))
        #expect(problem.title == "This book took too long to open")
        #expect(problem.symbol == "clock")
    }

    @Test func someoneElsesErrorKeepsItsOwnWords() {
        let problem = PreviewProblem(group: .archive, error: Foreign())
        #expect(problem.title == "Couldn't open this archive")
        #expect(problem.detail == "The disk went away.")
    }

    @Test func libarchiveTellsLockedFromDamagedOnlyInItsMessage() {
        func isProtected(_ message: String?) -> Bool {
            if case .protected = LibArchive.failure(message, fallback: "libarchive: read failed") { return true }
            return false
        }
        #expect(isProtected("libarchive: Passphrase required for this entry"))
        #expect(isProtected("libarchive: The archive header is encrypted, but currently not supported"))
        #expect(isProtected("libarchive: Encryption is not supported"))
        #expect(!isProtected("libarchive: Truncated input file (needed 512 bytes, only 0 available)"))
        #expect(!isProtected(nil))
    }

    @Test func rightsFilesGiveTheSchemeAway() {
        let adobe = Data("<adept:rights xmlns:adept=\"http://ns.adobe.com/adept\"/>".utf8)
        #expect(EPUBDocument.protectionScheme(files: ["META-INF/rights.xml": adobe]) == "Adobe DRM")
        #expect(EPUBDocument.protectionScheme(files: ["META-INF/sinf.xml": Data("<sinf/>".utf8)]) == "Apple FairPlay")
        #expect(EPUBDocument.protectionScheme(files: ["META-INF/license.lcpl": Data("{}".utf8)]) == "Readium LCP")
        let lcp = Data("<RetrievalMethod URI=\"license.lcpl#/encryption/content_key\"/>".utf8)
        #expect(EPUBDocument.protectionScheme(files: ["META-INF/encryption.xml": lcp]) == "Readium LCP")
        #expect(EPUBDocument.protectionScheme(files: ["META-INF/encryption.xml": Data("<encryption/>".utf8)]) == nil)
    }
}
