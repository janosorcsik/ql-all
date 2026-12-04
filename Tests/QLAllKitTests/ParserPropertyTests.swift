import CryptoKit
import Foundation
import Testing
@testable import QLAllKit

// More property tests; see PropertyTests.swift for the generator.

// MARK: - PalmDOC

@Suite struct PalmDOCProperties {

    /// A well-formed stream and the text it must decompress to.
    private static func stream(_ g: inout SeededGenerator) -> (bytes: [UInt8], text: [UInt8]) {
        var bytes: [UInt8] = []
        var text: [UInt8] = []
        for _ in 0..<Int.random(in: 0...60, using: &g) {
            switch Int.random(in: 0..<5, using: &g) {
            case 0:
                bytes.append(0); text.append(0)
            case 1:
                let run = (0..<Int.random(in: 1...8, using: &g)).map { _ in UInt8.random(in: 0...255, using: &g) }
                bytes.append(UInt8(run.count)); bytes += run; text += run
            case 2:
                let b = UInt8.random(in: 9...0x7F, using: &g)
                bytes.append(b); text.append(b)
            case 3:
                let b = UInt8.random(in: 0xC0...0xFF, using: &g)
                bytes.append(b); text += [0x20, b ^ 0x80]
            default:
                guard !text.isEmpty else { continue }
                let distance = Int.random(in: 1...min(text.count, 0x7FF), using: &g)
                let length = Int.random(in: 3...10, using: &g)
                let combined = UInt16(0x8000) | UInt16(distance << 3) | UInt16(length - 3)
                bytes += [UInt8(combined >> 8), UInt8(combined & 0xFF)]
                for _ in 0..<length { text.append(text[text.count - distance]) }
            }
        }
        return (bytes, text)
    }

    @Test func wellFormedStreamsDecompressToTheirText() {
        Property.check { g, _ in
            let (bytes, text) = Self.stream(&g)
            guard MOBIDocument.depalmdoc(bytes, limit: 1 << 20) == text else {
                throw PropertyFailure("decompressed text differs")
            }
        }
    }

    /// Whatever the bytes, output stops within one token of the limit: the
    /// longest token is a ten byte back-reference.
    @Test func outputNeverRunsMoreThanOneTokenOverTheLimit() {
        Property.check(cases: 1_000) { g, _ in
            let bytes = (0..<Int.random(in: 0...200, using: &g)).map { _ in UInt8.random(in: 0...255, using: &g) }
            let limit = Int.random(in: 0...64, using: &g)
            let out = MOBIDocument.depalmdoc(bytes, limit: limit)
            guard out.count <= limit + 10 else { throw PropertyFailure("\(out.count) bytes for a limit of \(limit)") }
        }
    }

    /// A smaller limit gives the start of what a larger one gives.
    @Test func aSmallerLimitGivesAPrefix() {
        Property.check(cases: 1_000) { g, _ in
            let (bytes, _) = Self.stream(&g)
            let full = MOBIDocument.depalmdoc(bytes, limit: 1 << 20)
            let cut = MOBIDocument.depalmdoc(bytes, limit: Int.random(in: 0...full.count + 1, using: &g))
            guard full.starts(with: cut) else { throw PropertyFailure("limited output is not a prefix") }
        }
    }
}

// MARK: - Ragged lines

@Suite struct RaggedLineProperties {

    private static func text(_ g: inout SeededGenerator) -> Data {
        let pieces = ["a", "b", "\n", " ", "é", "ß", "€", "中", "😀", "𝄞", "\t", "x"]
        let string = (0..<Int.random(in: 0...40, using: &g)).map { _ in pieces.randomElement(using: &g)! }.joined()
        return Data(string.utf8)
    }

    private static func isUTF8(_ data: Data) -> Bool { String(data: data, encoding: .utf8) != nil }

    /// A window cut anywhere in valid UTF-8 and then trimmed must still be
    /// valid UTF-8, or the decoder falls back to a legacy codepage.
    @Test func trimmedHeadWindowIsValidUTF8() {
        Property.check(cases: 2_000) { g, _ in
            let data = Self.text(&g)
            let window = data.prefix(Int.random(in: 0...data.count, using: &g))
            let trimmed = TextFileReader.droppingRaggedLastLine(Data(window))
            guard Self.isUTF8(trimmed) else { throw PropertyFailure("invalid UTF-8 after trimming the end") }
            guard window.starts(with: trimmed) else { throw PropertyFailure("result is not a prefix") }
            guard !trimmed.contains(0x0A) || window.lastIndex(of: 0x0A).map({ trimmed.count == $0 }) == true else {
                throw PropertyFailure("kept a newline that was not the cut")
            }
        }
    }

    @Test func trimmedTailWindowIsValidUTF8() {
        Property.check(cases: 2_000) { g, _ in
            let data = Self.text(&g)
            let window = data.suffix(Int.random(in: 0...data.count, using: &g))
            let trimmed = TextFileReader.droppingRaggedFirstLine(Data(window))
            guard Self.isUTF8(trimmed) else { throw PropertyFailure("invalid UTF-8 after trimming the start") }
            guard window.reversed().starts(with: trimmed.reversed()) else {
                throw PropertyFailure("result is not a suffix")
            }
        }
    }

    /// UTF-16 cuts stay on a code unit, so the result has an even length.
    @Test func utf16TrimKeepsWholeCodeUnits() {
        Property.check(cases: 1_000) { g, _ in
            let string = (0..<Int.random(in: 0...30, using: &g)).map { _ in ["a", "\n", "é", "😀", "中"].randomElement(using: &g)! }.joined()
            let bom: [UInt8] = Bool.random(using: &g) ? [0xFF, 0xFE] : [0xFE, 0xFF]
            let little = bom == [0xFF, 0xFE]
            let data = Data(bom) + Data(string.data(using: little ? .utf16LittleEndian : .utf16BigEndian)!)
            let window = data.prefix(Int.random(in: 0...data.count, using: &g))
            let trimmed = TextFileReader.droppingRaggedLastLine(Data(window))
            guard trimmed.count % 2 == 0 else { throw PropertyFailure("odd length \(trimmed.count)") }
            guard window.starts(with: trimmed) else { throw PropertyFailure("not a prefix") }
        }
    }
}

// MARK: - Torrent parser

@Suite struct TorrentProperties {

    private static func string(_ s: String) -> [UInt8] { Array("\(s.utf8.count):\(s)".utf8) }
    private static func integer(_ n: Int64) -> [UInt8] { Array("i\(n)e".utf8) }

    /// A dictionary with its keys in sorted order, as bencode wants.
    private static func dictionary(_ pairs: [String: [UInt8]]) -> [UInt8] {
        [UInt8(ascii: "d")] + pairs.keys.sorted().flatMap { string($0) + pairs[$0]! } + [UInt8(ascii: "e")]
    }

    private static func torrent(_ g: inout SeededGenerator) -> (data: Data, info: [UInt8], sizes: [Int64]) {
        let sizes = (0..<Int.random(in: 1...8, using: &g)).map { _ in Int64.random(in: 0...50_000_000, using: &g) }
        var info: [String: [UInt8]] = [
            "name": string("name\(Int.random(in: 0...99, using: &g))"),
            "piece length": integer(Int64(1 << Int.random(in: 14...22, using: &g))),
            "pieces": string(String(repeating: "a", count: 20)),
        ]
        if Bool.random(using: &g) && sizes.count == 1 {
            info["length"] = integer(sizes[0])
        } else {
            info["files"] = [UInt8(ascii: "l")] + sizes.enumerated().flatMap { index, size in
                dictionary(["length": integer(size), "path": [UInt8(ascii: "l")] + string("f\(index)") + [UInt8(ascii: "e")]])
            } + [UInt8(ascii: "e")]
        }
        let infoBytes = dictionary(info)
        let root = dictionary(["announce": string("http://tracker.example/announce"), "info": infoBytes])
        return (Data(root), infoBytes, sizes)
    }

    @Test func totalsAndInfoHashAreExact() {
        Property.check { g, _ in
            let (data, info, sizes) = Self.torrent(&g)
            let meta = try TorrentParser.parse(data: data)
            guard meta.totalSize == sizes.reduce(0, +) else { throw PropertyFailure("total size \(meta.totalSize)") }
            guard meta.fileCount == sizes.count else { throw PropertyFailure("file count \(meta.fileCount)") }
            guard meta.files.map(\.size) == sizes else { throw PropertyFailure("file sizes differ") }
            let expected = Insecure.SHA1.hash(data: Data(info)).map { String(format: "%02x", $0) }.joined()
            guard meta.infoHash == expected else { throw PropertyFailure("info hash differs") }
        }
    }

    /// Damaged torrents are refused with the parser's own errors, never a trap.
    @Test func damagedTorrentsOnlyThrowTheirOwnErrors() {
        Property.check(cases: 1_000) { g, _ in
            var bytes = [UInt8](Self.torrent(&g).data)
            for _ in 0..<Int.random(in: 1...4, using: &g) {
                let position = Int.random(in: 0..<bytes.count, using: &g)
                switch Int.random(in: 0..<3, using: &g) {
                case 0: bytes[position] = UInt8.random(in: 0...255, using: &g)
                case 1: bytes.remove(at: position)
                default: bytes.insert(UInt8.random(in: 0...255, using: &g), at: position)
                }
                if bytes.isEmpty { break }
            }
            do { _ = try TorrentParser.parse(data: Data(bytes)) }
            catch is BencodeError {} catch is TorrentParseError {}
        }
    }
}
