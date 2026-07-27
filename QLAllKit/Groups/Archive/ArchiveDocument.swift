//
//  ArchiveDocument.swift
//  QLAllKit
//
//  The listing behind an archive preview: a real directory tree built from the
//  flat entry list libarchive hands back, plus the totals a user actually wants
//  to know before deciding whether to unpack something.
//

import Foundation

/// A browsable archive listing.
public struct ArchiveDocument: Sendable {
    /// One row in the tree. Directories are `children`-bearing; files are leaves.
    public final class Node: @unchecked Sendable {
        public let name: String
        public let path: String
        public let isDirectory: Bool
        public let size: Int64
        public let modified: Date?
        public let mode: UInt16
        public let symlinkTarget: String?
        public fileprivate(set) var children: [Node]

        /// Total uncompressed bytes underneath this node, files included.
        public fileprivate(set) var totalSize: Int64

        fileprivate init(name: String, path: String, isDirectory: Bool,
                         size: Int64 = 0, modified: Date? = nil,
                         mode: UInt16 = 0, symlinkTarget: String? = nil) {
            self.name = name
            self.path = path
            self.isDirectory = isDirectory
            self.size = size
            self.modified = modified
            self.mode = mode
            self.symlinkTarget = symlinkTarget
            self.children = []
            self.totalSize = isDirectory ? 0 : max(0, size)
        }
    }

    public let roots: [Node]
    public let fileCount: Int
    public let directoryCount: Int
    public let symlinkCount: Int
    /// Sum of every entry's uncompressed size. `libarchive` reports -1 for
    /// entries whose size the format does not record up front; those count 0.
    public let uncompressedSize: Int64
    /// Size of the archive file itself.
    public let compressedSize: Int64
    public let format: String

    /// Formats whose entry count can run into six figures. Beyond this the
    /// outline view stops being useful and the walk stops being cheap, so the
    /// listing is cut short and the header says so.
    public static let entryLimit = 20_000
    public private(set) var isTruncated: Bool

    public init(url: URL) throws {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        compressedSize = (attributes?[.size] as? NSNumber)?.int64Value ?? 0

        var entries = try LibArchive.list(at: url)
        isTruncated = entries.count > Self.entryLimit
        if isTruncated { entries = Array(entries.prefix(Self.entryLimit)) }
        guard !entries.isEmpty else { throw QLAllError.empty }

        var files = 0
        var directories = 0
        var symlinks = 0
        var bytes: Int64 = 0
        for entry in entries {
            if entry.isSymlink { symlinks += 1 }
            if entry.isDirectory {
                directories += 1
            } else {
                files += 1
                if entry.size > 0 { bytes += entry.size }
            }
        }
        fileCount = files
        directoryCount = directories
        symlinkCount = symlinks
        uncompressedSize = bytes
        format = Self.formatName(for: url)
        roots = Self.buildTree(from: entries)
    }

    /// Turns the flat path list into a tree.
    ///
    /// Intermediate directories are synthesised: plenty of archives list
    /// `src/main.c` without ever listing `src/`, and a tree that only shows
    /// what the writer happened to record is a confusing tree.
    private static func buildTree(from entries: [LibArchive.Entry]) -> [Node] {
        let root = Node(name: "", path: "", isDirectory: true)
        var index: [String: Node] = ["": root]

        func directory(at path: String) -> Node {
            if let existing = index[path] { return existing }
            let slash = path.lastIndex(of: "/")
            let parentPath = slash.map { String(path[path.startIndex..<$0]) } ?? ""
            let name = slash.map { String(path[path.index(after: $0)...]) } ?? path
            let node = Node(name: name, path: path, isDirectory: true)
            let parent = directory(at: parentPath)
            parent.children.append(node)
            index[path] = node
            return node
        }

        for entry in entries {
            // Archives write `./foo` and trailing slashes inconsistently.
            var path = entry.path
            while path.hasPrefix("./") { path.removeFirst(2) }
            while path.hasSuffix("/") { path.removeLast() }
            guard !path.isEmpty, path != "." else { continue }

            if entry.isDirectory {
                _ = directory(at: path)
                continue
            }

            let slash = path.lastIndex(of: "/")
            let parentPath = slash.map { String(path[path.startIndex..<$0]) } ?? ""
            let name = slash.map { String(path[path.index(after: $0)...]) } ?? path
            let node = Node(name: name, path: path, isDirectory: false,
                            size: max(0, entry.size), modified: entry.modified,
                            mode: entry.mode, symlinkTarget: entry.symlinkTarget)
            directory(at: parentPath).children.append(node)
        }

        accumulate(root)
        sort(root)
        return root.children
    }

    /// Rolls file sizes up into their directories, depth first.
    @discardableResult
    private static func accumulate(_ node: Node) -> Int64 {
        guard node.isDirectory else { return node.totalSize }
        var sum: Int64 = 0
        for child in node.children { sum += accumulate(child) }
        node.totalSize = sum
        return sum
    }

    /// Directories first, then case-insensitive by name — Finder's order.
    private static func sort(_ node: Node) {
        node.children.sort { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        for child in node.children where child.isDirectory { sort(child) }
    }

    private static func formatName(for url: URL) -> String {
        let name = url.lastPathComponent.lowercased()
        for (suffix, label) in Self.compoundFormats where name.hasSuffix(suffix) {
            return label
        }
        let ext = url.pathExtension.lowercased()
        return Self.simpleFormats[ext] ?? (ext.isEmpty ? "Archive" : ext.uppercased())
    }

    /// Checked before the plain extension so `.tar.gz` does not read as "GZ".
    private static let compoundFormats: [(String, String)] = [
        (".tar.gz", "TAR.GZ"), (".tar.bz2", "TAR.BZ2"), (".tar.xz", "TAR.XZ"),
        (".tar.lz", "TAR.LZ"), (".tar.zst", "TAR.ZST")
    ]

    private static let simpleFormats: [String: String] = [
        "zip": "ZIP", "zipx": "ZIP", "7z": "7-Zip", "rar": "RAR",
        "tar": "TAR", "tgz": "TAR.GZ", "tbz": "TAR.BZ2", "tbz2": "TAR.BZ2",
        "txz": "TAR.XZ", "tlz": "TAR.LZ", "gz": "GZip", "bz2": "BZip2",
        "xz": "XZ", "lz": "LZip", "cpio": "CPIO", "iso": "ISO 9660",
        "pkg": "Installer Package", "xar": "XAR", "xip": "XIP",
        "jar": "Java Archive", "war": "Web Archive", "apk": "Android Package",
        "whl": "Python Wheel", "deb": "Debian Package", "rpm": "RPM Package",
        "cab": "Cabinet", "lha": "LHA", "cbz": "Comic Book (ZIP)",
        "cbr": "Comic Book (RAR)", "epub": "EPUB", "ipsw": "iOS Firmware"
    ]
}

public extension ArchiveDocument {
    /// Header line: `ZIP · 214 files, 18 folders · 4.2 MB on disk, 11.8 MB unpacked · 36%`
    var summary: String {
        var parts: [String] = [format]

        var counts: [String] = ["\(fileCount) file\(fileCount == 1 ? "" : "s")"]
        if directoryCount > 0 {
            counts.append("\(directoryCount) folder\(directoryCount == 1 ? "" : "s")")
        }
        if symlinkCount > 0 {
            counts.append("\(symlinkCount) link\(symlinkCount == 1 ? "" : "s")")
        }
        parts.append(counts.joined(separator: ", "))

        var sizes = "\(Self.bytes(compressedSize)) on disk"
        if uncompressedSize > 0 {
            sizes += ", \(Self.bytes(uncompressedSize)) unpacked"
        }
        parts.append(sizes)

        // Ratio as "space saved", the way every archiver states it. Solid
        // archives can exceed 100% saving on the last entry's estimate, and a
        // store-only zip is slightly *larger* than its contents, so clamp.
        if uncompressedSize > 0, compressedSize > 0 {
            let saved = 100 - Int((Double(compressedSize) / Double(uncompressedSize) * 100).rounded())
            if saved > 0 { parts.append("\(saved)% smaller") }
        }
        if isTruncated { parts.append("first \(Self.entryLimit) entries") }

        return parts.joined(separator: " · ")
    }

    static func bytes(_ value: Int64) -> String {
        guard value > 0 else { return "—" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB]
        return formatter.string(fromByteCount: value)
    }

    /// `rwxr-xr-x`, or empty when the format did not record permissions.
    static func permissions(_ mode: UInt16) -> String {
        guard mode != 0 else { return "" }
        let bits = ["r", "w", "x"]
        var result = ""
        for shift in stride(from: 6, through: 0, by: -3) {
            for (offset, letter) in bits.enumerated() {
                let mask = UInt16(1 << (shift + 2 - offset))
                result += (mode & mask) != 0 ? letter : "-"
            }
        }
        return result
    }
}
