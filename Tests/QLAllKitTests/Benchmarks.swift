import Foundation
import Markdown
import SwiftSubtitles
import Testing
@testable import QLAllKit

// Time from a file on disk to a finished preview view, per renderer and size.
// Off unless QLALL_BENCH is set, so `make test` stays fast: run `make bench`.
// Each line is `BENCH <group> <size> <median ms> <min ms>`.

@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["QLALL_BENCH"] != nil))
struct Benchmarks {

    private static let sizes = ["small", "medium", "large"]

    private func measure<R: PreviewRenderer>(_ group: String, _ size: String, _ renderer: R.Type, _ url: URL,
                                              runs: Int = 5) async {
        var times: [Double] = []
        var outcome = ""
        for run in 0...runs {
            let started = ContinuousClock.now
            do { _ = try await R().prepare(url: url) } catch { outcome = " (\(type(of: error)): \(error.localizedDescription))" }
            let elapsed = started.duration(to: .now)
            if run > 0 { times.append(Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15) }
        }
        times.sort()
        print(String(format: "BENCH %@ %@ %.1f %.1f", group, size, times[times.count / 2], times[0]) + outcome)
    }

    @Test func markdown() async throws {
        let fixture = try Fixture()
        for (size, sections) in zip(Self.sizes, [10, 200, 2_000]) {
            let block = """
                ## Section

                A paragraph with **bold**, *italic*, `code` and a [link](https://example.com) in it, long enough \
                to wrap across a line or two when it is laid out in the panel.

                - one
                - two with `code`
                  - nested

                | a | b | c |
                |---|---|---|
                | 1 | 2 | 3 |

                ```swift
                let x = 1
                ```

                """
            let url = try fixture.file("\(size).md", String(repeating: block, count: sections))
            await measure("markdown", size, MarkdownPreviewRenderer.self, url)
        }
    }

    @Test func code() async throws {
        let fixture = try Fixture()
        for (size, lines) in zip(Self.sizes, [200, 5_000, 50_000]) {
            let text = (0..<lines).map { "    func f\($0)(_ a: Int) -> String { return \"v\\(a)\" } // comment \($0)" }.joined(separator: "\n")
            await measure("code", size, CodePreviewRenderer.self, try fixture.file("\(size).swift", text))
        }
    }

    @Test func csv() async throws {
        let fixture = try Fixture()
        for (size, rows) in zip(Self.sizes, [100, 5_000, 50_000]) {
            let text = (0..<rows).map { r in (0..<8).map { "cell \(r)-\($0)" }.joined(separator: ",") }.joined(separator: "\n")
            await measure("csv", size, CodePreviewRenderer.self, try fixture.file("\(size).csv", text))
        }
    }

    @Test func subtitle() async throws {
        let fixture = try Fixture()
        for (size, cues) in zip(Self.sizes, [100, 2_000, 20_000]) {
            let text = (0..<cues).map { i -> String in
                let s = i * 3
                return "\(i + 1)\n\(clock(s)),000 --> \(clock(s + 2)),500\n<i>Line \(i)</i> of dialogue\nsecond line\n"
            }.joined(separator: "\n")
            await measure("subtitle", size, SubtitlePreviewRenderer.self, try fixture.file("\(size).srt", text))
        }
    }

    private func clock(_ seconds: Int) -> String {
        String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }

    @Test func torrent() async throws {
        let fixture = try Fixture()
        func string(_ s: String) -> String { "\(s.utf8.count):\(s)" }
        for (size, files) in zip(Self.sizes, [10, 1_000, 20_000]) {
            let list = (0..<files).map { "d6:lengthi\(1_000_000 + $0)e4:pathl\(string("dir\($0 % 50)"))\(string("file\($0).bin"))ee" }.joined()
            let info = "d5:filesl\(list)e4:name\(string("bench"))12:piece lengthi262144e6:pieces20:aaaaaaaaaaaaaaaaaaaae"
            let url = try fixture.file("\(size).torrent", "d8:announce\(string("http://t.example/a"))4:info\(info)e")
            await measure("torrent", size, TorrentPreviewRenderer.self, url)
        }
    }

    @Test func archive() async throws {
        let fixture = try Fixture()
        for (size, files) in zip(Self.sizes, [10, 500, 5_000]) {
            let root = "tree-\(size)"
            for i in 0..<files { try fixture.file("\(root)/d\(i % 40)/f\(i).txt", "content \(i)") }
            try fixture.run("/bin/sh", ["-c", "/usr/bin/zip -qr \(size).zip \(root)"])
            await measure("archive", size, ArchivePreviewRenderer.self, fixture.directory.appendingPathComponent("\(size).zip"))
        }
    }

    @Test func epub() async throws {
        let fixture = try Fixture()
        for (size, chapters) in zip(Self.sizes, [2, 40, 400]) {
            let book = "book-\(size)"
            try fixture.file("\(book)/mimetype", "application/epub+zip")
            try fixture.file("\(book)/META-INF/container.xml", """
                <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0"><rootfiles>\
                <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
                """)
            let items = (0..<chapters).map { "<item id=\"c\($0)\" href=\"c\($0).xhtml\" media-type=\"application/xhtml+xml\"/>" }.joined()
            let spine = (0..<chapters).map { "<itemref idref=\"c\($0)\"/>" }.joined()
            try fixture.file("\(book)/OEBPS/content.opf", """
                <package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">\
                <dc:title>Bench</dc:title></metadata><manifest>\(items)</manifest><spine>\(spine)</spine></package>
                """)
            let paragraph = "<p>Some <b>bold</b> and <i>italic</i> text with a <a href=\"c0.xhtml\">link</a>, long enough to wrap onto a second line of the page.</p>"
            for c in 0..<chapters {
                try fixture.file("\(book)/OEBPS/c\(c).xhtml", """
                    <html xmlns="http://www.w3.org/1999/xhtml"><body><h1>Chapter \(c)</h1>\(String(repeating: paragraph, count: 60))</body></html>
                    """)
            }
            try fixture.run("/bin/sh", ["-c", "cd \(book) && /usr/bin/zip -qX -0 ../\(size).epub mimetype && /usr/bin/zip -qXr ../\(size).epub META-INF OEBPS"])
            await measure("epub", size, EPUBPreviewRenderer.self, fixture.directory.appendingPathComponent("\(size).epub"))
        }
    }

    // MARK: Where the time goes

    private func stage<T>(_ group: String, _ name: String, runs: Int = 3, _ body: () throws -> T) rethrows -> T {
        var times: [Double] = []
        var result: T!
        for run in 0...runs {
            let started = ContinuousClock.now
            result = try body()
            let elapsed = started.duration(to: .now)
            if run > 0 { times.append(Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15) }
        }
        times.sort()
        print(String(format: "BENCH %@ stage %@ %.1f", group, name, times[times.count / 2]))
        return result
    }

    @Test func markdownStages() throws {
        let fixture = try Fixture()
        let block = "## Section\n\nA paragraph with **bold**, *italic*, `code` and a [link](https://example.com) in it, long enough to wrap across a line or two when it is laid out in the panel.\n\n- one\n- two with `code`\n  - nested\n\n| a | b | c |\n|---|---|---|\n| 1 | 2 | 3 |\n\n```swift\nlet x = 1\n```\n\n"
        let url = try fixture.file("stages.md", String(repeating: block, count: 2_000))
        let document = try stage("markdown", "read+depth") { try MarkdownDocument(url: url) }
        let tree = stage("markdown", "parse") { document.parsed() }
        let text = stage("markdown", "build") { MarkdownAttributedBuilder.build(tree, theme: .reading, baseURL: url, diagrams: nil) }
        let content = MarkdownReaderView.Content(text: text, summary: "")
        stage("markdown", "view") { _ = MarkdownReaderView(content: content, theme: .reading) }
    }

    @Test func subtitleStages() throws {
        let fixture = try Fixture()
        let text = (0..<20_000).map { i -> String in
            let s = i * 3
            return "\(i + 1)\n\(clock(s)),000 --> \(clock(s + 2)),500\n<i>Line \(i)</i> of dialogue\nsecond line\n"
        }.joined(separator: "\n")
        let url = try fixture.file("stages.srt", text)
        let raw = try stage("subtitle", "read+decode") { try TextFileReader.decode(try TextFileReader.data(at: url, limit: SubtitleDocument.sizeLimit)).text }
        let safe = try stage("subtitle", "sanitize") { try #require(try SubtitleSanitizer.sanitize(raw, format: "srt")) }
        let parsed = try stage("subtitle", "library parse") { try Subtitles(content: safe.text, expectedExtension: "srt") }
        stage("subtitle", "markup+entries") {
            parsed.cues.prefix(SubtitleDocument.cueLimit).map { SubtitleMarkup.styled($0.text, format: "srt") }
        }
        _ = try stage("subtitle", "whole document") { try SubtitleDocument(url: url) }
    }
}
