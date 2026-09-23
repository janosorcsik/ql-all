import CryptoKit
import Foundation

/// Parses a `.torrent` file's raw bytes (bencode) into `TorrentMetadata`.
enum TorrentParser {
    static func parse(data: Data) throws -> TorrentMetadata {
        var decoder = BencodeDecoder(data: data)
        let root = try decoder.decodeRoot()
        guard case .dictionary = root.value else { throw TorrentParseError.rootIsNotADictionary }

        guard let info = root.value(forKey: "info") else { throw TorrentParseError.missingInfoDictionary }

        let name = info.value(forKey: "name.utf-8")?.asUTF8String
            ?? info.value(forKey: "name")?.asUTF8String
        guard let name else { throw TorrentParseError.missingName }

        let pieceLength = info.value(forKey: "piece length")?.asInteger
        let isPrivate = (info.value(forKey: "private")?.asInteger ?? 0) != 0

        let (files, isMultiFile) = try parseFiles(info: info, rootName: name, pieceLength: pieceLength)
        let totalSize = files.reduce(Int64(0)) { $0.saturatingAdd($1.size) }

        // Info-hash is SHA-1 of the info dictionary's *original bytes*,
        // never a re-encoding of the parsed structure.
        let infoBytes = data.subdata(in: info.byteRange)
        let infoHash = Insecure.SHA1.hash(data: infoBytes)
            .map { String(format: "%02x", $0) }
            .joined()

        let trackers = parseTrackers(root: root)

        let creationDate = root.value(forKey: "creation date")?.asInteger
            .map { Date(timeIntervalSince1970: TimeInterval($0)) }
        let createdBy = root.value(forKey: "created by")?.asUTF8String
        let comment = root.value(forKey: "comment.utf-8")?.asUTF8String
            ?? root.value(forKey: "comment")?.asUTF8String

        return TorrentMetadata(
            name: name,
            totalSize: totalSize,
            infoHash: infoHash,
            pieceLength: pieceLength,
            isPrivate: isPrivate,
            comment: comment,
            createdBy: createdBy,
            creationDate: creationDate,
            trackers: trackers,
            files: files,
            isMultiFile: isMultiFile
        )
    }

    private static func parseFiles(
        info: BencodeNode,
        rootName: String,
        pieceLength: Int64?
    ) throws -> (files: [TorrentFileEntry], isMultiFile: Bool) {
        if let fileList = info.value(forKey: "files")?.asList {
            var entries: [TorrentFileEntry] = []
            var byteOffset: Int64 = 0
            for fileNode in fileList {
                guard let length = fileNode.value(forKey: "length")?.asInteger, length >= 0 else {
                    throw TorrentParseError.missingFileLength
                }
                let pathSegments = fileNode.value(forKey: "path.utf-8")?.asList
                    ?? fileNode.value(forKey: "path")?.asList
                let path = pathSegments.map(Self.path(from:)) ?? ""
                let pieces = pieceSpan(offset: byteOffset, length: length, pieceLength: pieceLength)
                entries.append(TorrentFileEntry(path: path.isEmpty ? "Unnamed File" : path,
                                                size: length, pieceCount: pieces))
                byteOffset = byteOffset.saturatingAdd(length)
            }
            return (entries, true)
        }

        // Single-file torrent: length lives directly on the info dictionary.
        guard let length = info.value(forKey: "length")?.asInteger, length >= 0 else {
            throw TorrentParseError.missingFileLength
        }
        let pieces = pieceSpan(offset: 0, length: length, pieceLength: pieceLength)
        return ([TorrentFileEntry(path: rootName, size: length, pieceCount: pieces)], false)
    }

    /// Deepest path the tree will build, and the longest segment kept. A real
    /// torrent is a few levels deep with names under 255 bytes; a crafted one
    /// can carry millions of segments, and the tree builder keeps one string
    /// per prefix.
    static let maxPathDepth = 64
    static let maxSegmentBytes = 255

    /// Joins a `path` list, keeping segments that are not valid UTF-8 (older
    /// clients wrote the local codepage) rather than silently dropping them.
    private static func path(from segments: [BencodeNode]) -> String {
        segments.prefix(maxPathDepth)
            .compactMap(\.asString)
            .map { String(decoding: $0.prefix(maxSegmentBytes), as: UTF8.self) }
            // The tree splits on "/", so one inside a segment would invent a
            // directory that is not there.
            .map { $0.replacingOccurrences(of: "/", with: "∕") }
            .filter { !$0.isEmpty }
            .joined(separator: "/")
    }

    private static func pieceSpan(offset: Int64, length: Int64, pieceLength: Int64?) -> Int {
        guard let pieceLength, pieceLength > 0, length > 0 else { return 0 }
        let startPiece = offset / pieceLength
        let endPiece = offset.saturatingAdd(length - 1) / pieceLength
        return Int(clamping: endPiece - startPiece + 1)
    }

    private static func parseTrackers(root: BencodeNode) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []

        func add(_ tracker: String) {
            guard !tracker.isEmpty, !seen.contains(tracker) else { return }
            seen.insert(tracker)
            ordered.append(tracker)
        }

        if let announce = root.value(forKey: "announce")?.asUTF8String {
            add(announce)
        }

        // announce-list is a list of tiers; each tier is normally a list of
        // URL strings, but some encoders flatten it to a bare list of
        // strings, so both shapes are handled.
        if let tiers = root.value(forKey: "announce-list")?.asList {
            for tier in tiers {
                if let url = tier.asUTF8String {
                    add(url)
                } else if let urls = tier.asList {
                    for entry in urls {
                        if let url = entry.asUTF8String { add(url) }
                    }
                }
            }
        }

        return ordered
    }
}
