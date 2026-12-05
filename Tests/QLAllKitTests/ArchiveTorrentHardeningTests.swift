import Foundation
import Testing
@testable import QLAllKit

/// Stream archives whose bodies inflate to gigabytes, built without ever
/// writing the gigabytes out: gzip members concatenate, so one small
/// compressed block of zeros repeated is a body of any size.
private enum Bomb {
    /// 32 MB of zeros, gzipped: about 32 KB.
    static let zeros = Result {
        let fixture = try Fixture()
        try fixture.file("zeros", Data(count: 32 * 1024 * 1024))
        try fixture.run("/usr/bin/gzip", ["-9", "zeros"])
        return try Data(contentsOf: fixture.directory.appendingPathComponent("zeros.gz"))
    }

    /// What the archives below unpack to: 16 GB, some three seconds of
    /// inflating for a reader that walks through it.
    static let chunks = 512
    static var size: Int { chunks * 32 * 1024 * 1024 }

    static func gzip(_ data: Data) throws -> Data {
        let fixture = try Fixture()
        try fixture.file("part", data)
        try fixture.run("/usr/bin/gzip", ["part"])
        return try Data(contentsOf: fixture.directory.appendingPathComponent("part.gz"))
    }

    /// A ustar header, with the size in GNU's binary form so it can pass 8 GB.
    /// `prefix` is the leading part of a path too long for the name field.
    static func tarHeader(_ name: String, size: Int, prefix: String = "") -> Data {
        var block = [UInt8](repeating: 0, count: 512)
        func put(_ text: String, at offset: Int) {
            block.replaceSubrange(offset..<offset + text.utf8.count, with: text.utf8)
        }
        put(name, at: 0)
        put(prefix, at: 345)
        put("0000644", at: 100)
        block[124] = 0x80
        for index in 0..<8 { block[135 - index] = UInt8(truncatingIfNeeded: size >> (8 * index)) }
        put("00000000000", at: 136)
        put("        ", at: 148)
        put("0", at: 156)
        put("ustar", at: 257)
        put("00", at: 263)
        put(String(format: "%06o", block.reduce(0) { $0 + Int($1) }), at: 148)
        block[154] = 0
        return Data(block)
    }

    static func tarEntry(_ name: String, _ contents: String) -> Data {
        let body = Data(contents.utf8)
        return tarHeader(name, size: body.count) + body + Data(count: (512 - body.count % 512) % 512)
    }

    /// `a.txt`, a 16 GB `big.bin`, `c.txt`.
    static func tarGz() throws -> Data {
        var archive = try gzip(tarEntry("a.txt", "a") + tarHeader("big.bin", size: size))
        let chunk = try zeros.get()
        for _ in 0..<chunks { archive.append(chunk) }
        archive.append(try gzip(tarEntry("c.txt", "c") + Data(count: 1024)))
        return archive
    }
}

@Suite struct ArchiveBudgetTests {

    @Test func stoppingAtTheLimitDoesNotInflateTheDeclinedBody() throws {
        let fixture = try Fixture()
        let url = try fixture.file("bomb.tar.gz", Bomb.tarGz())

        var listing: LibArchive.Listing?
        let elapsed = try ContinuousClock().measure {
            listing = try LibArchive.list(at: url, limit: 1, deadline: .now + .seconds(30))
        }
        #expect(listing?.entries.map(\.path) == ["a.txt"])
        #expect(listing?.isTruncated == true)
        #expect(elapsed < .seconds(1))
    }

    @Test func deadlineHoldsInsideABody() throws {
        let fixture = try Fixture()
        let url = try fixture.file("bomb.tar.gz", Bomb.tarGz())

        var listing: LibArchive.Listing?
        let elapsed = try ContinuousClock().measure {
            listing = try LibArchive.list(at: url, limit: 100, deadline: .now + .milliseconds(50))
        }
        #expect(listing?.entries.map(\.path) == ["a.txt", "big.bin"])
        #expect(listing?.isTruncated == true)
        #expect(listing?.isDamaged == false)
        #expect(elapsed < .seconds(1))
    }

    @Test func cancellationIsSeenInsideABody() async throws {
        let fixture = try Fixture()
        let url = try fixture.file("bomb.tar.gz", Bomb.tarGz())

        let task = Task.detached {
            try LibArchive.list(at: url, limit: 100, deadline: .now + .seconds(30))
        }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    /// No body to skip here: cpio hunts through the zeros for its next
    /// header inside one libarchive call, which only the byte source can end.
    @Test func deadlineHoldsInsideAHeaderRead() throws {
        let fixture = try Fixture()
        try fixture.file("a.txt", "a")
        try fixture.run("/usr/bin/tar", ["--format", "cpio", "-cf", "a.cpio", "a.txt"])
        let cpio = try Data(contentsOf: fixture.directory.appendingPathComponent("a.cpio"))
        // Up to the trailer record, so the reader goes looking for more.
        let trailer = try #require(cpio.range(of: Data("070707".utf8), in: 6..<cpio.count))
        var archive = try Bomb.gzip(cpio.prefix(upTo: trailer.lowerBound))
        let chunk = try Bomb.zeros.get()
        for _ in 0..<Bomb.chunks { archive.append(chunk) }
        let url = try fixture.file("garbage.cpio.gz", archive)

        var listing: LibArchive.Listing?
        let elapsed = try ContinuousClock().measure {
            listing = try LibArchive.list(at: url, limit: 100, deadline: .now + .milliseconds(50))
        }
        #expect(listing?.entries.map(\.path) == ["a.txt"])
        #expect(listing?.isTruncated == true)
        #expect(listing?.isDamaged == false)
        #expect(elapsed < .seconds(1))
    }

    @Test func extractGivesUpAtItsDeadline() throws {
        let fixture = try Fixture()
        let url = try fixture.file("not-a-book.epub", Bomb.tarGz())

        var found: [String: Data]?
        let elapsed = try ContinuousClock().measure {
            found = try LibArchive.extract(at: url, paths: ["a.txt", "c.txt"],
                                           deadline: .now + .milliseconds(50))
        }
        #expect(found == ["a.txt": Data("a".utf8)])
        #expect(elapsed < .seconds(1))
    }

    @Test func aRepeatedNameDoesNotHideLaterPaths() throws {
        let fixture = try Fixture()
        try fixture.file("dup.txt", "dup")
        try fixture.file("other.txt", "other")
        try fixture.run("/usr/bin/tar", ["-cf", "dup.tar", "dup.txt", "dup.txt", "other.txt"])

        let found = try LibArchive.extract(at: fixture.directory.appendingPathComponent("dup.tar"),
                                           paths: ["dup.txt", "other.txt"])
        #expect(found["dup.txt"] == Data("dup".utf8))
        #expect(found["other.txt"] == Data("other".utf8))
    }
}

@Suite struct ArchiveFormatTests {

    @Test func aTextSpecIsNotAnArchive() throws {
        let fixture = try Fixture()
        let url = try fixture.file("spec.tar", "#mtree\n./secret.txt type=file\n./etc type=dir\n")
        #expect(throws: QLAllError.self) { try ArchiveDocument(url: url) }
        #expect(throws: QLAllError.self) { try LibArchive.extract(at: url, paths: ["./secret.txt"]) }
    }

    @Test(arguments: [("7zip", "pkg.7z"), ("cpio", "pkg.cpio"), ("iso9660", "pkg.iso"),
                      ("xar", "pkg.xar"), ("ar", "pkg.deb"), ("zip", "pkg.jar")])
    func formatsNamedOneByOneStillList(format: String, name: String) throws {
        let fixture = try Fixture()
        try fixture.file("README", "hi")
        try fixture.run("/usr/bin/tar", ["--format", format, "-cf", name, "README"])

        let document = try ArchiveDocument(url: fixture.directory.appendingPathComponent(name))
        #expect(document.roots.map(\.name) == ["README"])
    }

    /// zstd, lz4, lzop, grzip and lrzip are only readable by running the
    /// program of that name; the stream's opening bytes are enough to be
    /// told so instead.
    @Test(arguments: [
        ("pkg.tar.lzo", [0x89, 0x4C, 0x5A, 0x4F, 0x00, 0x0D, 0x0A, 0x1A, 0x0A] as [UInt8]),
        ("pkg.tar.lz4", [0x04, 0x22, 0x4D, 0x18]),
        ("pkg.tar.lrz", Array("LRZI".utf8) + [0x00, 0x06]),
        ("pkg.tar.grz", Array("GRZipII".utf8) + [0x00, 0x02, 0x04, 0x3A, 0x29]),
    ])
    func compressionThatNeedsAProgramIsRefused(name: String, magic: [UInt8]) throws {
        let fixture = try Fixture()
        let url = try fixture.file(name, Data(magic) + Data(count: 64))
        #expect { try ArchiveDocument(url: url) } throws: { error in
            if case QLAllError.unsupported = error { true } else { false }
        }
    }

    /// A real Zstandard frame (one raw block), which lists wherever a `zstd`
    /// is on PATH if libarchive is allowed to go looking for it.
    @Test(arguments: ["pkg.tar.zst", "pkg.tzst", "README.zst"])
    func zstandardIsRefusedNotHandedToAProgram(name: String) throws {
        let fixture = try Fixture()
        let tar = Bomb.tarEntry("README", "hi") + Data(count: 1024)
        var frame = Data([0x28, 0xB5, 0x2F, 0xFD, 0x60])
        frame.append(contentsOf: [UInt8(truncatingIfNeeded: tar.count - 256), UInt8((tar.count - 256) >> 8)])
        let block = tar.count << 3 | 1
        frame.append(contentsOf: [UInt8(truncatingIfNeeded: block), UInt8(truncatingIfNeeded: block >> 8), UInt8(block >> 16)])
        let url = try fixture.file(name, frame + tar)

        #expect { try ArchiveDocument(url: url) } throws: { error in
            guard case QLAllError.unsupported = error else { return false }
            return error.localizedDescription.contains("Zstandard")
        }
        #expect(throws: QLAllError.self) { try LibArchive.extract(at: url, paths: ["README"]) }
    }

    @Test func foldersCountAgainstTheRowLimit() throws {
        let fixture = try Fixture()
        // Every file under 63 folders of its own: 64 rows each.
        var tar = Data()
        for index in 0..<700 {
            tar += Bomb.tarHeader(String(repeating: "d/", count: 49) + "f", size: 0,
                                  prefix: "r\(index)/" + String(repeating: "d/", count: 12) + "d")
        }
        let url = try fixture.file("deep.tar", tar + Data(count: 1024))

        let document = try ArchiveDocument(url: url)
        #expect(document.fileCount == 700)
        #expect(document.shownEntryCount == ArchiveDocument.rowLimit / 64)
        #expect(rowCount(document.roots, \.children) == ArchiveDocument.rowLimit)
        #expect(document.isTruncated)
        #expect(document.summary.contains("showing the first \(ArchiveDocument.rowLimit / 64) entries"))
    }

    @Test func aTarWhoseFirstFileIsNamedLikeAMagicStillLists() throws {
        let fixture = try Fixture()
        try fixture.file("LRZI", "not a compressed stream")
        try fixture.run("/usr/bin/tar", ["-cf", "named.tar", "LRZI"])

        let document = try ArchiveDocument(url: fixture.directory.appendingPathComponent("named.tar"))
        #expect(document.roots.map(\.name) == ["LRZI"])
    }

    @Test func anOrdinaryArchiveShowsEveryEntry() throws {
        let fixture = try Fixture()
        try fixture.file("pkg/src/main.c", "int main(){}")
        try fixture.file("pkg/README", "hi")
        try fixture.run("/usr/bin/zip", ["-qr", "pkg.zip", "pkg"])

        let document = try ArchiveDocument(url: fixture.directory.appendingPathComponent("pkg.zip"))
        #expect(document.shownEntryCount == 4)
        #expect(!document.isTruncated)
        #expect(!document.summary.contains("showing"))
    }

    @Test func symlinksCountAsLinksOnly() throws {
        let fixture = try Fixture()
        try fixture.file("pkg/README", "hi")
        try FileManager.default.createSymbolicLink(
            atPath: fixture.directory.appendingPathComponent("pkg/link").path, withDestinationPath: "README")
        try fixture.run("/usr/bin/tar", ["-cf", "pkg.tar", "pkg"])

        let document = try ArchiveDocument(url: fixture.directory.appendingPathComponent("pkg.tar"))
        #expect(document.fileCount == 1)
        #expect(document.symlinkCount == 1)
        #expect(document.directoryCount == 1)
    }
}

@Suite struct TorrentHardeningTests {

    @Test func elementCountIsCapped() {
        var decoder = BencodeDecoder(data: Data(("l" + String(repeating: "le", count: 2_100_000) + "e").utf8))
        #expect(throws: BencodeError.self) { try decoder.decodeRoot() }
    }

    @Test func aHugeFlatTorrentCountsEveryFileAndShowsTheFirst() throws {
        let fixture = try Fixture()
        let files = "l" + (0..<30_000).map { "d6:lengthi3e4:pathl\(s("f\($0)"))ee" }.joined() + "e"
        let url = try fixture.file("flat.torrent", torrent(files: files))

        let document = try TorrentDocument(url: url)
        #expect(document.metadata.fileCount == 30_000)
        #expect(document.metadata.totalSize == 90_000)
        #expect(document.metadata.files.count == TorrentDocument.fileLimit)
        #expect(document.shownFileCount == TorrentDocument.fileLimit)
        #expect(document.roots.count == TorrentDocument.fileLimit)
        #expect(document.isTruncated)
        #expect(document.summary.contains("showing the first"))
    }

    @Test func foldersCountAgainstTheRowLimit() throws {
        let fixture = try Fixture()
        // Every file under 63 folders of its own: 64 rows each.
        let tail = String(repeating: s("d"), count: 62) + s("leaf")
        let files = "l" + (0..<1_000).map { "d6:lengthi1e4:pathl\(s("r\($0)"))\(tail)ee" }.joined() + "e"
        let url = try fixture.file("nested.torrent", torrent(files: files))

        let document = try TorrentDocument(url: url)
        #expect(document.metadata.fileCount == 1_000)
        #expect(document.shownFileCount == TorrentDocument.rowLimit / 64)
        #expect(rowCount(document.roots, \.children) == TorrentDocument.rowLimit)
        #expect(document.isTruncated)
    }

    @Test func aSmallMultiFileTorrentParsesFullyAndIsNotTruncated() throws {
        let fixture = try Fixture()
        let files = "ld6:lengthi100e4:pathl\(s("a"))\(s("one.txt"))eed6:lengthi50e4:pathl\(s("two.txt"))eee"
        let url = try fixture.file("ok.torrent",
                                   torrent(files: files, root: "8:announce\(s("http://tracker/announce"))"))

        let document = try TorrentDocument(url: url)
        #expect(document.metadata.totalSize == 150)
        #expect(document.metadata.files.count == 2)
        #expect(document.roots.map(\.name) == ["a", "two.txt"])
        #expect(document.roots.first?.totalSize == 100)
        #expect(document.metadata.trackers == ["http://tracker/announce"])
        #expect(document.magnetLink.hasPrefix("magnet:?xt=urn:btih:\(document.metadata.infoHash)"))
        #expect(document.shownFileCount == 2)
        #expect(!document.isTruncated)
        #expect(!document.summary.contains("showing"))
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

    @Test func trackersAndHeaderTextsAreBounded() throws {
        let fixture = try Fixture()
        let long = String(repeating: "x", count: 100_000)
        let tiers = (0..<5_000).map { "l\(s("http://t\($0)/announce"))e" }.joined()
        let root = "8:announce\(s("http://" + long))13:announce-listl\(tiers)e7:comment\(s(long))10:created by\(s(long))"
        let url = try fixture.file("long.torrent",
                                   torrent(files: "ld6:lengthi1e4:pathl\(s("a"))eee", root: root, name: long))

        let metadata = try TorrentDocument(url: url).metadata
        #expect(metadata.trackers.count == TorrentParser.maxTrackers)
        #expect(metadata.trackers.first == "http://t0/announce")
        #expect(metadata.name.unicodeScalars.count == TorrentParser.maxTextLength + 1)
        #expect(metadata.comment?.unicodeScalars.count == TorrentParser.maxTextLength + 1)
        #expect(metadata.createdBy?.unicodeScalars.count == TorrentParser.maxTextLength + 1)
    }

    /// BEP 52: a file is a dictionary whose empty key holds its length.
    private func leaf(_ length: Int) -> String {
        "d0:d6:lengthi\(length)e11:pieces root32:\(String(repeating: "r", count: 32))ee"
    }

    @Test func v2OnlyTorrentListsItsFileTree() throws {
        let fixture = try Fixture()
        let tree = "d\(s("dir"))d\(s("a.txt"))\(leaf(100))\(s("sub"))d\(s("b.bin"))\(leaf(40_000))ee\(s("top.txt"))\(leaf(5))e"
        let url = try fixture.file("v2.torrent",
            "d4:infod9:file tree\(tree)12:meta versioni2e4:name4:pack12:piece lengthi16384eee")

        let document = try TorrentDocument(url: url)
        #expect(document.metadata.files.map(\.path) == ["dir/a.txt", "dir/sub/b.bin", "top.txt"])
        #expect(document.metadata.files.map(\.pieceCount) == [1, 3, 1])
        #expect(document.metadata.totalSize == 40_105)
        #expect(document.metadata.isMultiFile)
        #expect(document.roots.map(\.name) == ["dir", "top.txt"])
        #expect(document.metadata.infoHash.count == 64)
        #expect(document.magnetLink.hasPrefix("magnet:?xt=urn:btmh:1220\(document.metadata.infoHash)"))
    }

    @Test func v2OnlySingleFileTorrent() throws {
        let fixture = try Fixture()
        let url = try fixture.file("v2.torrent",
            "d4:infod9:file treed\(s("movie.mkv"))\(leaf(123_456))e12:meta versioni2e4:name\(s("movie.mkv"))12:piece lengthi16384eee")

        let document = try TorrentDocument(url: url)
        #expect(!document.metadata.isMultiFile)
        #expect(document.roots.map(\.name) == ["movie.mkv"])
        #expect(document.metadata.totalSize == 123_456)
    }

    @Test func v2FileWithoutALengthIsRejected() throws {
        let fixture = try Fixture()
        let url = try fixture.file("v2.torrent",
            "d4:infod9:file treed1:ad0:deee12:meta versioni2e4:name4:pack12:piece lengthi16384eee")
        #expect(throws: QLAllError.self) { try TorrentDocument(url: url) }
    }

    @Test func hybridTorrentStillReadsItsV1List() throws {
        let fixture = try Fixture()
        let info = "d9:file treed\(s("a.txt"))\(leaf(100))e5:filesld6:lengthi100e4:pathl\(s("a.txt"))eee"
            + "12:meta versioni2e4:name4:pack12:piece lengthi16384e6:pieces0:e"
        let document = try TorrentDocument(url: try fixture.file("hybrid.torrent", "d4:info\(info)e"))
        #expect(document.metadata.files.map(\.path) == ["a.txt"])
        #expect(!document.metadata.isV2Only)
        #expect(document.metadata.infoHash.count == 40)
        #expect(document.magnetLink.hasPrefix("magnet:?xt=urn:btih:"))
    }
}
