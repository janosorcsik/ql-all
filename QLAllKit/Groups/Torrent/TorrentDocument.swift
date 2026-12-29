import Foundation

public struct TorrentDocument: Sendable {
    static let sizeLimit = 8 * 1024 * 1024 // .torrent files are small; 8 MB is generous headroom

    /// Torrents can declare hundreds of thousands of files; the outline stops here.
    public static let fileLimit = 20_000
    /// Rows including folders: a crafted torrent can nest each file under dozens of its own.
    static let rowLimit = 2 * fileLimit

    public let roots: [FileNode]
    public let metadata: TorrentMetadata
    public let magnetLink: String
    public let shownFileCount: Int
    public var isTruncated: Bool { shownFileCount < metadata.fileCount }

    public init(url: URL) throws {
        let data = try TextFileReader.data(at: url, limit: Self.sizeLimit)
        guard !data.isEmpty else { throw QLAllError.empty }
        try Task.checkCancellation()

        let parsed: TorrentMetadata
        do {
            parsed = try TorrentParser.parse(data: data)
        } catch {
            throw QLAllError.malformed(error.localizedDescription)
        }
        guard !parsed.files.isEmpty else { throw QLAllError.empty }

        self.metadata = parsed
        (self.roots, self.shownFileCount) = FileTree.build(parsed.files.map {
            // A single file's path is the torrent name, which may hold a "/".
            FileTree.Entry(path: parsed.isMultiFile ? $0.path.split(separator: "/").joined(separator: "/") : $0.path.replacingOccurrences(of: "/", with: "∕"),
                           size: $0.size, pieceCount: $0.pieceCount)
        }, rowLimit: Self.rowLimit)
        self.magnetLink = Self.buildMagnetLink(metadata: parsed)
    }

    private static func buildMagnetLink(metadata: TorrentMetadata) -> String {
        // v2 hashes are multihashes: `1220` announces 32 bytes of SHA-256.
        var link = metadata.isV2Only
            ? "magnet:?xt=urn:btmh:1220\(metadata.infoHash)" : "magnet:?xt=urn:btih:\(metadata.infoHash)"
        if let encodedName = metadata.name.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed) {
            link += "&dn=\(encodedName)"
        }
        for tracker in metadata.trackers.prefix(20) {
            if let encodedTracker = tracker.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed) {
                link += "&tr=\(encodedTracker)"
            }
        }
        return link
    }
}

private extension CharacterSet {
    /// Conservative: `&`, `=`, `:`, `/` and the like get percent-encoded.
    static let urlQueryValueAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()
}

public extension TorrentDocument {
    /// e.g. "3 files · 4.2 GB · 1 MiB pieces · private"
    var summary: String {
        var parts: [String] = []
        parts.append(Human.count(metadata.fileCount, "file"))
        parts.append(Human.bytes(metadata.totalSize))
        if let pieceLength = metadata.pieceLength {
            // Powers of two, so binary units: 256 KiB, not 262 KB.
            parts.append("\(ByteCountFormatter.string(fromByteCount: pieceLength, countStyle: .binary)) pieces")
        }
        if metadata.isPrivate {
            parts.append("private tracker")
        }
        if isTruncated {
            parts.append("showing the first \(Human.count(shownFileCount, "file"))")
        }
        return Human.fields(parts)
    }
}
