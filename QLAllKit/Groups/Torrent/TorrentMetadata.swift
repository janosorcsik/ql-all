import Foundation

/// One entry from a multi-file torrent's `info.files` list (or the single
/// synthesized entry for a single-file torrent).
public struct TorrentFileEntry: Sendable {
    public let path: String
    public let size: Int64
    public let pieceCount: Int
}

/// Everything extracted from a `.torrent` file's bencoded contents.
///
/// This is a superset of what a typical bencode-torrent-reader needs: on top
/// of name/size/hash/trackers/files, it also carries the presentation-layer
/// fields (piece length, creation date, created-by, comment, private flag)
/// that a rich preview header wants to show.
public struct TorrentMetadata: Sendable {
    public let name: String
    public let totalSize: Int64
    public let infoHash: String
    public let pieceLength: Int64?
    public let isPrivate: Bool
    public let comment: String?
    public let createdBy: String?
    public let creationDate: Date?
    public let trackers: [String]
    /// The first `TorrentDocument.fileLimit` files; `fileCount` and
    /// `totalSize` cover all of them.
    public let files: [TorrentFileEntry]
    public let fileCount: Int
    public let isMultiFile: Bool
    /// BitTorrent v2 with no v1 file list: `infoHash` is the SHA-256 one.
    public let isV2Only: Bool
}

enum TorrentParseError: Error, LocalizedError {
    case rootIsNotADictionary
    case missingInfoDictionary
    case missingName
    case missingFileLength

    var errorDescription: String? {
        switch self {
        case .rootIsNotADictionary: return "The torrent's root bencode value is not a dictionary."
        case .missingInfoDictionary: return "The torrent is missing its info dictionary."
        case .missingName: return "The torrent's info dictionary has no name."
        case .missingFileLength: return "A file entry in the torrent is missing its length."
        }
    }
}
