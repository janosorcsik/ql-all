import Foundation
import Testing
@testable import QLAllKit

@Suite struct TorrentTests {

    /// Bencode string: `<length>:<bytes>`.
    private func s(_ text: String) -> String { "\(text.utf8.count):\(text)" }

    private func torrent(files: String, name: String = "pack") -> String {
        "d8:announce\(s("http://tracker/announce"))4:infod5:files\(files)4:name\(s(name))12:piece lengthi16384e6:pieces0:ee"
    }

    @Test func parsesMultiFileTreeAndTotals() throws {
        let fixture = try Fixture()
        let files = "ld6:lengthi100e4:pathl\(s("a"))\(s("one.txt"))eed6:lengthi50e4:pathl\(s("two.txt"))eee"
        let url = try fixture.file("ok.torrent", torrent(files: files))

        let document = try TorrentDocument(url: url)
        #expect(document.metadata.totalSize == 150)
        #expect(document.metadata.files.count == 2)
        #expect(document.roots.map(\.name) == ["a", "two.txt"])
        #expect(document.roots.first?.totalSize == 100)
        #expect(document.metadata.trackers == ["http://tracker/announce"])
        #expect(document.magnetLink.hasPrefix("magnet:?xt=urn:btih:\(document.metadata.infoHash)"))
    }

    @Test func stringLengthNearIntMaxIsRejectedNotACrash() {
        var decoder = BencodeDecoder(data: Data("9223372036854775807:abc".utf8))
        #expect(throws: (any Error).self) { try decoder.decodeRoot() }
    }

    @Test func hugeFileLengthsSaturateInsteadOfOverflowing() throws {
        let fixture = try Fixture()
        let big = "9223372036854775807"
        let files = "ld6:lengthi\(big)e4:pathl\(s("x"))eed6:lengthi\(big)e4:pathl\(s("y"))eee"
        let url = try fixture.file("big.torrent", torrent(files: files))

        let document = try TorrentDocument(url: url)
        #expect(document.metadata.totalSize == .max)
    }

    @Test func negativeLengthIsRejected() throws {
        let fixture = try Fixture()
        let files = "ld6:lengthi-5e4:pathl\(s("x"))eee"
        let url = try fixture.file("neg.torrent", torrent(files: files))
        #expect(throws: QLAllError.self) { try TorrentDocument(url: url) }
    }

    @Test func pathDepthIsCapped() throws {
        let fixture = try Fixture()
        let segments = String(repeating: s("d"), count: 5_000) + s("leaf")
        let files = "ld6:lengthi1e4:pathl\(segments)eee"
        let url = try fixture.file("deep.torrent", torrent(files: files))

        let document = try TorrentDocument(url: url)
        let path = try #require(document.metadata.files.first?.path)
        #expect(path.split(separator: "/").count == TorrentParser.maxPathDepth)
    }

    @Test func nonUTF8SegmentsAreKeptNotDropped() throws {
        let fixture = try Fixture()
        var data = Data("d4:infod5:filesld6:lengthi1e4:pathl3:".utf8)
        data.append(contentsOf: [0x66, 0xE9, 0x65]) // "fée" in Latin-1
        data.append(Data("eee4:name4:pack12:piece lengthi16384e6:pieces0:ee".utf8))
        let url = try fixture.file("latin1.torrent", data)

        let document = try TorrentDocument(url: url)
        let path = try #require(document.metadata.files.first?.path)
        #expect(path != "Unnamed File")
        #expect(path.hasPrefix("f"))
    }
}
