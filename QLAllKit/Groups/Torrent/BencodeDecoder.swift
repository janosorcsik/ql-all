import Foundation

/// Minimal Bencode (BitTorrent's encoding format) reader.
///
/// Bencode has exactly four shapes: integers (`i<digits>e`), byte strings
/// (`<length>:<bytes>`), lists (`l...e`) and dictionaries (`d...e`), where
/// keys are always byte strings. This decoder walks a `.torrent` file's raw
/// bytes once, left to right, with no backtracking.
enum BencodeValue {
    case integer(Int64)
    case string(Data)
    case list([BencodeNode])
    case dictionary([(key: Data, value: BencodeNode)])
}

/// A decoded value together with the exact byte range it occupied in the
/// source file. The range matters for the `info` dictionary specifically:
/// a torrent's info-hash is the SHA-1 of the dictionary's *original bytes*,
/// not a re-encoding of the parsed structure (bencode has no canonical
/// re-serialization guarantee across implementations).
struct BencodeNode {
    let value: BencodeValue
    let byteRange: Range<Int>
}

enum BencodeError: Error, LocalizedError {
    case truncated
    case unrecognizedToken(UInt8)
    case malformedInteger
    case malformedStringLength
    case dictionaryKeyNotAString
    case extraBytesAfterRoot
    case nestedTooDeeply
    case tooManyElements

    var errorDescription: String? {
        switch self {
        case .truncated: return "Bencode data ended unexpectedly."
        case .unrecognizedToken(let byte): return "Unrecognized bencode token 0x\(String(byte, radix: 16))."
        case .malformedInteger: return "Malformed bencode integer."
        case .malformedStringLength: return "Malformed bencode string length prefix."
        case .dictionaryKeyNotAString: return "Bencode dictionary key was not a byte string."
        case .extraBytesAfterRoot: return "Trailing bytes after the root bencode value."
        case .nestedTooDeeply: return "Bencode structure nested too deeply."
        case .tooManyElements: return "Bencode data has too many elements."
        }
    }
}

struct BencodeDecoder {
    private let bytes: [UInt8]
    private var cursor: Int = 0
    private var depth: Int = 0
    private var nodes: Int = 0

    /// Real torrents nest 3–4 levels. A hostile file could nest thousands of
    /// `l`/`d` openers and blow the stack inside a sandboxed extension.
    private static let maxDepth = 64

    /// Values the decoder will build. Each costs some 40 bytes of memory
    /// however little it takes on disk (`le` is two bytes), so the file size
    /// limit alone does not bound what a file decodes to. The densest real
    /// structure, a flat list of one-letter files, is a value per six bytes:
    /// 1.4 million in a torrent at `TorrentDocument.sizeLimit`.
    private static let maxNodes = 2_000_000

    init(data: Data) {
        self.bytes = [UInt8](data)
    }

    /// Decodes the single root value at the start of the buffer. Torrent
    /// files always have exactly one root (a dictionary), so any bytes left
    /// over afterwards indicate corruption.
    mutating func decodeRoot() throws -> BencodeNode {
        let root = try decodeNode()
        guard cursor == bytes.count else { throw BencodeError.extraBytesAfterRoot }
        return root
    }

    private mutating func decodeNode() throws -> BencodeNode {
        guard cursor < bytes.count else { throw BencodeError.truncated }
        nodes += 1
        guard nodes <= Self.maxNodes else { throw BencodeError.tooManyElements }
        let start = cursor
        switch bytes[cursor] {
        case UInt8(ascii: "i"):
            let value = try decodeInteger()
            return BencodeNode(value: .integer(value), byteRange: start..<cursor)
        case UInt8(ascii: "l"):
            try enter(); defer { depth -= 1 }
            cursor += 1
            var items: [BencodeNode] = []
            while try peek() != UInt8(ascii: "e") {
                items.append(try decodeNode())
            }
            cursor += 1 // consume 'e'
            return BencodeNode(value: .list(items), byteRange: start..<cursor)
        case UInt8(ascii: "d"):
            try enter(); defer { depth -= 1 }
            cursor += 1
            var pairs: [(key: Data, value: BencodeNode)] = []
            while try peek() != UInt8(ascii: "e") {
                let keyNode = try decodeNode()
                guard case .string(let keyData) = keyNode.value else {
                    throw BencodeError.dictionaryKeyNotAString
                }
                nodes -= 1 // a key is kept as its bytes, not as a node
                let valueNode = try decodeNode()
                pairs.append((key: keyData, value: valueNode))
            }
            cursor += 1 // consume 'e'
            return BencodeNode(value: .dictionary(pairs), byteRange: start..<cursor)
        case UInt8(ascii: "0")...UInt8(ascii: "9"):
            let data = try decodeByteString()
            return BencodeNode(value: .string(data), byteRange: start..<cursor)
        default:
            throw BencodeError.unrecognizedToken(bytes[cursor])
        }
    }

    private mutating func enter() throws {
        depth += 1
        guard depth <= Self.maxDepth else { throw BencodeError.nestedTooDeeply }
    }

    private func peek() throws -> UInt8 {
        guard cursor < bytes.count else { throw BencodeError.truncated }
        return bytes[cursor]
    }

    private mutating func decodeInteger() throws -> Int64 {
        // Format: i<digits>e, digits may have a leading '-'.
        cursor += 1 // consume 'i'
        let digitsStart = cursor
        while try peek() != UInt8(ascii: "e") {
            cursor += 1
        }
        let digitBytes = bytes[digitsStart..<cursor]
        cursor += 1 // consume 'e'
        guard let value = Int64(String(decoding: digitBytes, as: UTF8.self)) else {
            throw BencodeError.malformedInteger
        }
        return value
    }

    private mutating func decodeByteString() throws -> Data {
        // Format: <length>:<bytes>
        let lengthStart = cursor
        while try peek() != UInt8(ascii: ":") {
            cursor += 1
        }
        let lengthBytes = bytes[lengthStart..<cursor]
        cursor += 1 // consume ':'
        guard let length = Int(String(decoding: lengthBytes, as: UTF8.self)), length >= 0 else {
            throw BencodeError.malformedStringLength
        }
        // Subtract rather than add: a length near Int.max would overflow.
        guard length <= bytes.count - cursor else { throw BencodeError.truncated }
        let stringBytes = bytes[cursor..<(cursor + length)]
        cursor += length
        return Data(stringBytes)
    }
}

extension BencodeNode {
    /// Convenience accessor for dictionary lookups by UTF-8 key name.
    /// Returns `nil` if this node isn't a dictionary or the key is absent.
    func value(forKey key: String) -> BencodeNode? {
        guard case .dictionary(let pairs) = value else { return nil }
        let keyData = Data(key.utf8)
        return pairs.first(where: { $0.key == keyData })?.value
    }

    var asInteger: Int64? {
        if case .integer(let value) = value { return value }
        return nil
    }

    var asString: Data? {
        if case .string(let data) = value { return data }
        return nil
    }

    var asUTF8String: String? {
        guard let data = asString else { return nil }
        return String(data: data, encoding: .utf8)
    }

    var asList: [BencodeNode]? {
        if case .list(let items) = value { return items }
        return nil
    }
}
