import Foundation

/// A parsed `.torrent` file, with its files organized into a directory tree
/// ready for display in an outline view.
///
/// Torrent files only ever give a flat list of `path` components per file
/// (see `TorrentFileEntry`); the tree here is synthesized the same way
/// `ArchiveDocument` synthesizes one from a flat archive entry list — lazily
/// creating intermediate directory nodes as file paths are walked — but
/// written independently since this type's `Node` has different fields
/// (no modification date, no POSIX mode, no symlink target; it does carry a
/// piece count instead).
public struct TorrentDocument: Sendable {
    public final class Node: @unchecked Sendable {
        public let name: String
        public let path: String
        public let isDirectory: Bool
        public var size: Int64
        public let pieceCount: Int
        public fileprivate(set) var children: [Node] = []
        public fileprivate(set) var totalSize: Int64 = 0

        fileprivate init(name: String, path: String, isDirectory: Bool, size: Int64, pieceCount: Int) {
            self.name = name
            self.path = path
            self.isDirectory = isDirectory
            self.size = size
            self.pieceCount = pieceCount
        }
    }

    static let sizeLimit = 8 * 1024 * 1024 // .torrent files are small; 8 MB is generous headroom

    public let roots: [Node]
    public let metadata: TorrentMetadata
    public let magnetLink: String

    public init(url: URL) throws {
        let data = try TextFileReader.data(at: url, limit: Self.sizeLimit)
        guard !data.isEmpty else { throw QLAllError.empty }

        let parsed: TorrentMetadata
        do {
            parsed = try TorrentParser.parse(data: data)
        } catch {
            throw QLAllError.malformed(error.localizedDescription)
        }
        guard !parsed.files.isEmpty else { throw QLAllError.empty }

        self.metadata = parsed
        self.roots = Self.buildTree(from: parsed.files, isMultiFile: parsed.isMultiFile, rootName: parsed.name)
        self.magnetLink = Self.buildMagnetLink(metadata: parsed)
    }

    private static func buildTree(from files: [TorrentFileEntry], isMultiFile: Bool, rootName: String) -> [Node] {
        // Single-file torrents have exactly one leaf, no synthetic root needed.
        guard isMultiFile else {
            guard let only = files.first else { return [] }
            return [Node(name: only.path, path: only.path, isDirectory: false, size: only.size, pieceCount: only.pieceCount)]
        }

        let synthesizedRoot = Node(name: rootName, path: "", isDirectory: true, size: 0, pieceCount: 0)
        var index: [String: Node] = ["": synthesizedRoot]

        func directory(at path: String) -> Node {
            if let existing = index[path] { return existing }
            let name = String(path.split(separator: "/").last ?? "")
            let parentPath = path.contains("/") ? String(path[path.startIndex..<path.range(of: "/", options: .backwards)!.lowerBound]) : ""
            let node = Node(name: name, path: path, isDirectory: true, size: 0, pieceCount: 0)
            directory(at: parentPath).children.append(node)
            index[path] = node
            return node
        }

        for file in files {
            let components = file.path.split(separator: "/").map(String.init)
            guard !components.isEmpty else { continue }
            let leafName = components.last!
            let parentPath = components.dropLast().joined(separator: "/")
            let leaf = Node(name: leafName, path: file.path, isDirectory: false, size: file.size, pieceCount: file.pieceCount)
            directory(at: parentPath).children.append(leaf)
        }

        func accumulate(_ node: Node) -> Int64 {
            guard node.isDirectory else { return node.size }
            let sum = node.children.reduce(Int64(0)) { $0 + accumulate($1) }
            node.totalSize = sum
            return sum
        }
        _ = accumulate(synthesizedRoot)

        func sort(_ node: Node) {
            node.children.sort { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            node.children.forEach(sort)
        }
        sort(synthesizedRoot)

        return synthesizedRoot.children
    }

    private static func buildMagnetLink(metadata: TorrentMetadata) -> String {
        var link = "magnet:?xt=urn:btih:\(metadata.infoHash)"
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
    /// A conservative allowed-set for magnet link query values: alphanumerics
    /// plus a handful of characters that don't need escaping, everything
    /// else (including `&`, `=`, `:`, `/`) gets percent-encoded.
    static let urlQueryValueAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()
}

public extension TorrentDocument {
    /// A short one-line summary for the header, e.g.
    /// "3 files · 4.2 GB · 1 MiB pieces · private"
    var summary: String {
        var parts: [String] = []
        let fileCount = metadata.files.count
        parts.append(fileCount == 1 ? "1 file" : "\(fileCount) files")
        parts.append(Self.bytes(metadata.totalSize))
        if let pieceLength = metadata.pieceLength {
            parts.append("\(Self.bytes(pieceLength)) pieces")
        }
        if metadata.isPrivate {
            parts.append("private")
        }
        return parts.joined(separator: "  \u{00b7}  ")
    }

    static func bytes(_ count: Int64) -> String {
        guard count > 0 else { return "0 bytes" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .binary
        return formatter.string(fromByteCount: count)
    }
}
