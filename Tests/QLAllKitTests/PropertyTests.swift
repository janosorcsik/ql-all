import Foundation
import Testing
@testable import QLAllKit

// Property tests: each one states a rule a past fix protects, and checks it on
// many generated inputs. A failure prints its seed, so it can be replayed.

/// SplitMix64: small, fast and the same sequence on every run.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

enum Property {
    /// Runs `body` once per seed. `Issue.record` carries the seed on failure.
    static func check(cases: Int = 300, _ body: (inout SeededGenerator, UInt64) throws -> Void,
                      sourceLocation: SourceLocation = #_sourceLocation) {
        for seed in 0..<UInt64(cases) {
            var generator = SeededGenerator(seed: seed)
            do { try body(&generator, seed) } catch {
                Issue.record("seed \(seed): \(error)", sourceLocation: sourceLocation)
                return
            }
        }
    }
}

struct PropertyFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

// MARK: - Bencode

/// A bencode tree in the shape the decoder is expected to give back.
private indirect enum Tree: Equatable {
    case integer(Int64)
    case string([UInt8])
    case list([Tree])
    case dictionary([(key: [UInt8], value: Tree)])

    static func == (lhs: Tree, rhs: Tree) -> Bool {
        switch (lhs, rhs) {
        case let (.integer(a), .integer(b)): return a == b
        case let (.string(a), .string(b)): return a == b
        case let (.list(a), .list(b)): return a == b
        case let (.dictionary(a), .dictionary(b)):
            return a.count == b.count && zip(a, b).allSatisfy { $0.key == $1.key && $0.value == $1.value }
        default: return false
        }
    }

    static func random(_ g: inout SeededGenerator, depth: Int = 0) -> Tree {
        let kinds = depth >= 5 ? 2 : 4
        switch Int.random(in: 0..<kinds, using: &g) {
        case 0: return .integer(Int64.random(in: -1_000_000...1_000_000, using: &g))
        case 1: return .string(bytes(&g))
        case 2: return .list((0..<Int.random(in: 0...4, using: &g)).map { _ in random(&g, depth: depth + 1) })
        default:
            return .dictionary((0..<Int.random(in: 0...4, using: &g)).map { _ in
                (key: bytes(&g), value: random(&g, depth: depth + 1))
            })
        }
    }

    private static func bytes(_ g: inout SeededGenerator) -> [UInt8] {
        (0..<Int.random(in: 0...12, using: &g)).map { _ in UInt8.random(in: 0...255, using: &g) }
    }

    var encoded: [UInt8] {
        switch self {
        case .integer(let n): return Array("i\(n)e".utf8)
        case .string(let s): return Array("\(s.count):".utf8) + s
        case .list(let items): return [UInt8(ascii: "l")] + items.flatMap(\.encoded) + [UInt8(ascii: "e")]
        case .dictionary(let pairs):
            return [UInt8(ascii: "d")]
                + pairs.flatMap { Tree.string($0.key).encoded + $0.value.encoded }
                + [UInt8(ascii: "e")]
        }
    }

    init(_ node: BencodeNode) {
        switch node.value {
        case .integer(let n): self = .integer(n)
        case .string(let d): self = .string([UInt8](d))
        case .list(let items): self = .list(items.map(Tree.init))
        case .dictionary(let pairs): self = .dictionary(pairs.map { (key: [UInt8]($0.key), value: Tree($0.value)) })
        }
    }

    /// Every node's recorded byte range must be exactly that node's encoding.
    func rangesMatch(_ node: BencodeNode, in source: [UInt8]) -> Bool {
        guard Array(source[node.byteRange]) == encoded else { return false }
        switch (self, node.value) {
        case let (.list(trees), .list(nodes)):
            return zip(trees, nodes).allSatisfy { $0.rangesMatch($1, in: source) }
        case let (.dictionary(pairs), .dictionary(entries)):
            return zip(pairs, entries).allSatisfy { $0.value.rangesMatch($1.value, in: source) }
        default: return true
        }
    }
}

@Suite struct BencodeProperties {

    @Test func decodingAnEncodingGivesTheTreeBack() {
        Property.check { g, seed in
            let tree = Tree.random(&g)
            let bytes = tree.encoded
            var decoder = BencodeDecoder(data: Data(bytes))
            let node = try decoder.decodeRoot()
            guard Tree(node) == tree else { throw PropertyFailure("tree changed on the way through") }
            guard node.byteRange == 0..<bytes.count else { throw PropertyFailure("root range is not the whole input") }
            guard tree.rangesMatch(node, in: bytes) else { throw PropertyFailure("a node's byte range is wrong") }
        }
    }

    /// Bencode is prefix-free: a root value ends where its closing byte is,
    /// so no strict prefix of a valid file may decode.
    @Test func everyStrictPrefixIsRefused() {
        Property.check(cases: 100) { g, _ in
            let bytes = Tree.random(&g).encoded
            for length in 0..<bytes.count {
                var decoder = BencodeDecoder(data: Data(bytes[0..<length]))
                if (try? decoder.decodeRoot()) != nil {
                    throw PropertyFailure("a prefix of \(length) of \(bytes.count) bytes decoded")
                }
            }
        }
    }

    @Test func bytesAfterTheRootAreRefused() {
        Property.check { g, _ in
            let extra = (0..<Int.random(in: 1...6, using: &g)).map { _ in UInt8.random(in: 0...255, using: &g) }
            var decoder = BencodeDecoder(data: Data(Tree.random(&g).encoded + extra))
            do { _ = try decoder.decodeRoot(); throw PropertyFailure("trailing bytes accepted") }
            catch is BencodeError {}
        }
    }

    /// Whatever the bytes, the decoder returns or throws its own error type.
    @Test func arbitraryBytesNeverEscapeTheErrorType() {
        Property.check(cases: 2_000) { g, _ in
            let alphabet = Array("dlie:0123456789-xyz".utf8)
            let bytes: [UInt8] = (0..<Int.random(in: 0...40, using: &g)).map { _ in
                Bool.random(using: &g) ? alphabet.randomElement(using: &g)! : UInt8.random(in: 0...255, using: &g)
            }
            var decoder = BencodeDecoder(data: Data(bytes))
            do { _ = try decoder.decodeRoot() } catch is BencodeError {}
        }
    }

    @Test func nestingStopsAtSixtyFourLevels() throws {
        for levels in [1, 32, 63, 64] {
            var decoder = BencodeDecoder(data: Data((String(repeating: "l", count: levels)
                + String(repeating: "e", count: levels)).utf8))
            _ = try decoder.decodeRoot()
        }
        for levels in [65, 66, 500, 100_000] {
            var decoder = BencodeDecoder(data: Data((String(repeating: "l", count: levels)
                + String(repeating: "e", count: levels)).utf8))
            #expect(throws: BencodeError.self) { try decoder.decodeRoot() }
        }
    }

    /// A length prefix may promise more than the file holds, never more
    /// than the file is allowed to make the decoder allocate.
    @Test func aStringLongerThanTheInputIsRefused() {
        Property.check { g, _ in
            let promised = Int.random(in: 1...Int.max / 2, using: &g)
            let available = Int.random(in: 0..<promised.clamped(to: 0...64), using: &g)
            var decoder = BencodeDecoder(data: Data(Array("\(promised):".utf8) + [UInt8](repeating: 0x61, count: available)))
            #expect(throws: BencodeError.self) { try decoder.decodeRoot() }
        }
    }
}

private extension Int {
    func clamped(to range: ClosedRange<Int>) -> Int { Swift.min(Swift.max(self, range.lowerBound), range.upperBound) }
}

// MARK: - Subtitle sanitizer

@Suite struct SubtitleSanitizerProperties {

    private static let formats = ["srt", "vtt", "sbv", "lrc", "ass", "ssa", "sub"]

    /// Lines made of the pieces the formats look for, so generated files get
    /// past the first check often enough to reach the timing code.
    private static func line(_ g: inout SeededGenerator) -> String {
        let pieces = ["00:00:01,000", "00:00:02.500", "-->", " ", "[00:12.34]", "{1}{25}", "Dialogue:", "Format:",
                      "99:99:99,999", "0", "1", "text", "<i>", "{\\b1}", "WEBVTT", "[Events]", "\u{FEFF}", "\t",
                      "9999999999999999999", "\u{2028}", "é", "[Script Info]", "-", ",", ":"]
        return (0..<Int.random(in: 0...6, using: &g)).map { _ in pieces.randomElement(using: &g)! }.joined()
    }

    private static func file(_ g: inout SeededGenerator) -> String {
        (0..<Int.random(in: 0...30, using: &g)).map { _ in line(&g) }
            .joined(separator: ["\n", "\r\n", "\r"].randomElement(using: &g)!)
    }

    /// Only TTML is allowed to throw; every other format is rewritten.
    @Test func lineFormatsNeverThrowAndKnownFormatsAreRecognised() {
        Property.check(cases: 1_500) { g, _ in
            let text = Self.file(&g)
            for format in Self.formats {
                guard try SubtitleSanitizer.sanitize(text, format: format) != nil else {
                    throw PropertyFailure("\(format) not recognised")
                }
            }
            guard try SubtitleSanitizer.sanitize(text, format: "nope") == nil else {
                throw PropertyFailure("unknown format accepted")
            }
        }
    }

    /// The library drops a leading byte order mark; the sanitiser's output
    /// must never begin with one for it to drop a second time.
    @Test func outputNeverStartsWithAByteOrderMark() {
        Property.check(cases: 1_500) { g, _ in
            let text = Self.file(&g)
            for format in Self.formats {
                let out = try #require(try SubtitleSanitizer.sanitize("\u{FEFF}" + text, format: format)).text
                guard out.unicodeScalars.first != "\u{FEFF}" else { throw PropertyFailure("\(format) kept a BOM") }
            }
        }
    }

    /// A second pass finds nothing left to remove. Trailing blank lines are
    /// the exception: `enumerateLines` reports none after the last newline,
    /// so each pass drops one, which loses no cue.
    @Test func sanitisingTwiceChangesNothing() {
        Property.check(cases: 1_500) { g, _ in
            let text = Self.file(&g)
            for format in Self.formats {
                let once = try #require(try SubtitleSanitizer.sanitize(text, format: format)).text
                let twice = try #require(try SubtitleSanitizer.sanitize(once, format: format)).text
                func body(_ text: String) -> String {
                    var text = text
                    while text.last?.isNewline == true { text.removeLast() }
                    return text
                }
                guard body(once) == body(twice) else {
                    throw PropertyFailure("\(format) is not idempotent on \(text.debugDescription) -> \(once.debugDescription) -> \(twice.debugDescription)")
                }
            }
        }
    }
}
