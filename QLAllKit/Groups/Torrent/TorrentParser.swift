import CryptoKit
import Foundation

enum TorrentParser {
    static func parse(data: Data) throws -> TorrentMetadata {
        var decoder = BencodeDecoder(data: data)
        let root = try decoder.decodeRoot()
        guard case .dictionary = root.value else { throw TorrentParseError.rootIsNotADictionary }

        guard let info = root.value(forKey: "info") else { throw TorrentParseError.missingInfoDictionary }

        let name = (info.value(forKey: "name.utf-8")?.asUTF8String
            ?? info.value(forKey: "name")?.asUTF8String).map(Self.clipped)
        guard let name else { throw TorrentParseError.missingName }

        let pieceLength = info.value(forKey: "piece length")?.asInteger
        let isPrivate = (info.value(forKey: "private")?.asInteger ?? 0) != 0

        let listing = try parseFiles(info: info, rootName: name, pieceLength: pieceLength)

        // Hash the original bytes, never a re-encoding; v2-only torrents use SHA-256.
        let infoBytes = data.subdata(in: info.byteRange)
        let digest = listing.isV2Only
            ? Array(SHA256.hash(data: infoBytes)) : Array(Insecure.SHA1.hash(data: infoBytes))
        let infoHash = digest
            .map { String(format: "%02x", $0) }
            .joined()

        let trackers = parseTrackers(root: root)

        let creationDate = root.value(forKey: "creation date")?.asInteger
            .map { Date(timeIntervalSince1970: TimeInterval($0)) }
        let createdBy = root.value(forKey: "created by")?.asUTF8String.map(Self.clipped)
        let comment = (root.value(forKey: "comment.utf-8")?.asUTF8String
            ?? root.value(forKey: "comment")?.asUTF8String).map(Self.clipped)

        return TorrentMetadata(
            name: name,
            totalSize: listing.totalSize,
            infoHash: infoHash,
            pieceLength: pieceLength,
            isPrivate: isPrivate,
            comment: comment,
            createdBy: createdBy,
            creationDate: creationDate,
            trackers: trackers,
            files: listing.files,
            fileCount: listing.count,
            isMultiFile: listing.isMultiFile,
            isV2Only: listing.isV2Only
        )
    }

    private struct Listing {
        var files: [TorrentFileEntry] = []
        var count = 0
        var totalSize: Int64 = 0
        var isMultiFile = true
        var isV2Only = false
    }

    private static func parseFiles(
        info: BencodeNode,
        rootName: String,
        pieceLength: Int64?
    ) throws -> Listing {
        var listing = Listing()
        if let fileList = info.value(forKey: "files")?.asList {
            for fileNode in fileList {
                guard let length = fileNode.value(forKey: "length")?.asInteger, length >= 0 else {
                    throw TorrentParseError.missingFileLength
                }
                // Totals read every length; only shown files get a path built.
                if listing.files.count < TorrentDocument.fileLimit {
                    let pathSegments = fileNode.value(forKey: "path.utf-8")?.asList
                        ?? fileNode.value(forKey: "path")?.asList
                    let path = pathSegments.map(Self.path(from:)) ?? ""
                    let pieces = pieceSpan(offset: listing.totalSize, length: length, pieceLength: pieceLength)
                    listing.files.append(TorrentFileEntry(path: path.isEmpty ? "Unnamed File" : path,
                                                          size: length, pieceCount: pieces))
                }
                listing.totalSize = listing.totalSize.saturatingAdd(length)
            }
            listing.count = fileList.count
            return listing
        }

        // BitTorrent v2 without the v1 keys: the files are in `file tree`.
        if info.value(forKey: "length") == nil, let tree = info.value(forKey: "file tree") {
            try parseFileTree(tree, depth: 0, path: [], pieceLength: pieceLength, into: &listing)
            listing.isV2Only = true
            if listing.count == 1, let only = listing.files.first, !only.path.contains("/") {
                listing.files = [TorrentFileEntry(path: rootName, size: only.size, pieceCount: only.pieceCount)]
                listing.isMultiFile = false
            }
            return listing
        }

        guard let length = info.value(forKey: "length")?.asInteger, length >= 0 else {
            throw TorrentParseError.missingFileLength
        }
        let pieces = pieceSpan(offset: 0, length: length, pieceLength: pieceLength)
        listing.files = [TorrentFileEntry(path: rootName, size: length, pieceCount: pieces)]
        listing.count = 1
        listing.totalSize = length
        listing.isMultiFile = false
        return listing
    }

    /// v2 `file tree` (BEP 52): dictionaries keyed by path segment; the empty key marks a file.
    private static func parseFileTree(
        _ node: BencodeNode,
        depth: Int,
        path: [String],
        pieceLength: Int64?,
        into listing: inout Listing
    ) throws {
        guard case .dictionary(let pairs) = node.value else { return }
        for pair in pairs {
            if pair.key.isEmpty {
                guard let length = pair.value.value(forKey: "length")?.asInteger, length >= 0 else {
                    throw TorrentParseError.missingFileLength
                }
                if listing.files.count < TorrentDocument.fileLimit {
                    // v2 files each start on a piece boundary.
                    let pieces = pieceSpan(offset: 0, length: length, pieceLength: pieceLength)
                    listing.files.append(TorrentFileEntry(path: path.isEmpty ? "Unnamed File" : path.joined(separator: "/"),
                                                          size: length, pieceCount: pieces))
                }
                listing.count += 1
                listing.totalSize = listing.totalSize.saturatingAdd(length)
            } else if depth < maxPathDepth {
                let name = listing.files.count < TorrentDocument.fileLimit ? segment(pair.key) : ""
                try parseFileTree(pair.value, depth: depth + 1, path: name.isEmpty ? path : path + [name],
                                  pieceLength: pieceLength, into: &listing)
            }
        }
    }

    /// A crafted torrent can carry millions of segments, and the tree keeps a string per prefix.
    static let maxPathDepth = 64
    static let maxSegmentBytes = 255

    /// Keeps non-UTF-8 segments (older clients wrote the local codepage).
    private static func path(from segments: [BencodeNode]) -> String {
        segments.prefix(maxPathDepth)
            .compactMap(\.asString)
            .map(segment)
            .filter { !$0.isEmpty }
            .joined(separator: "/")
    }

    private static func segment(_ bytes: Data) -> String {
        String(decoding: bytes.prefix(maxSegmentBytes), as: UTF8.self)
            // The tree splits on "/".
            .replacingOccurrences(of: "/", with: "∕")
    }

    /// In Unicode scalars; uncut, a megabyte of text would still be laid out and percent-encoded.
    static let maxTextLength = 1_000

    private static func clipped(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard let end = scalars.index(scalars.startIndex, offsetBy: maxTextLength, limitedBy: scalars.endIndex),
              end != scalars.endIndex else { return text }
        return String(scalars[..<end]) + "…"
    }

    /// Overlong URLs are dropped rather than cut: a cut URL in the magnet link is wrong.
    static let maxTrackers = 1_000
    static let maxTrackerBytes = 2_048

    private static func pieceSpan(offset: Int64, length: Int64, pieceLength: Int64?) -> Int {
        guard let pieceLength, pieceLength > 0, length > 0 else { return 0 }
        let startPiece = offset / pieceLength
        let endPiece = offset.saturatingAdd(length - 1) / pieceLength
        return Int(clamping: endPiece - startPiece + 1)
    }

    private static func parseTrackers(root: BencodeNode) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []

        func add(_ node: BencodeNode) {
            guard ordered.count < maxTrackers,
                  let bytes = node.asString, !bytes.isEmpty, bytes.count <= maxTrackerBytes,
                  let tracker = String(data: bytes, encoding: .utf8),
                  seen.insert(tracker).inserted else { return }
            ordered.append(tracker)
        }

        if let announce = root.value(forKey: "announce") {
            add(announce)
        }

        // A list of tiers, though some encoders flatten it to a bare list of strings.
        if let tiers = root.value(forKey: "announce-list")?.asList {
            for tier in tiers {
                if let urls = tier.asList {
                    urls.forEach(add)
                } else {
                    add(tier)
                }
            }
        }

        return ordered
    }
}
