import Foundation

/// An archive's listing as a tree, plus the totals worth knowing before
/// unpacking it.
public struct ArchiveDocument: Sendable {
    public let roots: [FileNode]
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
    /// Wall-clock budget for the header walk. Stream formats decompress every
    /// body they skip, so a huge `.tar.xz` would otherwise take minutes.
    static let listingBudget: Duration = .seconds(4)
    /// Deepest path the tree builds and the longest path kept. Real archives
    /// are a few dozen levels at most; a crafted one can nest thousands deep,
    /// and the tree keeps a string per directory.
    static let maxDepth = 64
    static let maxPathBytes = 1024
    /// Rows the tree builds, synthesised folders included. A real archive
    /// has fewer folders than files; a crafted one puts each entry under
    /// dozens of its own, and every folder is a node and an index entry.
    static let rowLimit = 2 * entryLimit

    /// How many of the listed entries made it into `roots`.
    public let shownEntryCount: Int
    public private(set) var isTruncated: Bool
    /// A damaged header ended the listing early.
    public let isDamaged: Bool

    public init(url: URL) throws {
        compressedSize = Int64((try? TextFileReader.fileSize(of: url)) ?? 0)

        let singleFile = Self.isSingleCompressedFile(url)
        let listing = try LibArchive.list(at: url, limit: Self.entryLimit,
                                          deadline: .now + Self.listingBudget,
                                          allowRaw: singleFile)
        var entries = listing.entries
        isTruncated = listing.isTruncated
        isDamaged = listing.isDamaged
        guard !entries.isEmpty else { throw QLAllError.empty }
        // A lone compressed file lists as one entry called "data"; show the
        // name it will have once decompressed.
        if singleFile, entries.count == 1, let only = entries.first, only.path == "data" {
            entries = [LibArchive.Entry(path: url.deletingPathExtension().lastPathComponent,
                                        size: only.size, isDirectory: false, isSymlink: false,
                                        mode: only.mode, modified: only.modified, symlinkTarget: nil)]
        }

        var files = 0
        var directories = 0
        var symlinks = 0
        var bytes: Int64 = 0
        for entry in entries {
            if entry.isDirectory {
                directories += 1
            } else {
                // A link is a link, not a file as well.
                if entry.isSymlink { symlinks += 1 } else { files += 1 }
                if entry.size > 0 { bytes = bytes.saturatingAdd(entry.size) }
            }
        }
        fileCount = files
        directoryCount = directories
        symlinkCount = symlinks
        uncompressedSize = bytes
        format = Self.formatName(for: url)
        (roots, shownEntryCount) = FileTree.build(entries.map {
            FileTree.Entry(path: Self.bounded($0.path), isDirectory: $0.isDirectory, size: $0.size,
                           modified: $0.modified, mode: $0.mode, symlinkTarget: $0.symlinkTarget)
        }, rowLimit: Self.rowLimit)
        if shownEntryCount < entries.count { isTruncated = true }
    }

    /// Cuts a path to `maxDepth` components and `maxPathBytes`, and drops
    /// empty components so `a//b` does not invent an unnamed folder.
    private static func bounded(_ path: String) -> String {
        var components = path.split(separator: "/", omittingEmptySubsequences: true)
        if components.count > maxDepth { components = Array(components.suffix(maxDepth)) }
        var joined = components.joined(separator: "/")
        if path.hasSuffix("/") { joined += "/" }
        guard joined.utf8.count > maxPathBytes else { return joined }
        // Keep the tail: the file name is the part worth reading.
        return String(decoding: joined.utf8.suffix(maxPathBytes), as: UTF8.self)
    }

    /// `notes.txt.gz`, not `backup.tar.gz`: a single compressed stream with
    /// no archive inside.
    static func isSingleCompressedFile(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        guard ["gz", "bz2", "xz", "lz", "lzma", "z", "zst"].contains(ext) else { return false }
        return url.deletingPathExtension().pathExtension.lowercased() != "tar"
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

        var counts: [String] = [Human.count(fileCount, "file")]
        if directoryCount > 0 { counts.append(Human.count(directoryCount, "folder")) }
        if symlinkCount > 0 { counts.append(Human.count(symlinkCount, "link")) }
        parts.append(counts.joined(separator: ", "))

        var sizes = "\(Human.bytes(compressedSize)) on disk"
        if uncompressedSize > 0 {
            sizes += ", \(Human.bytes(uncompressedSize)) unpacked"
        }
        parts.append(sizes)

        // Ratio as "space saved", the way every archiver states it. Solid
        // archives can exceed 100% saving on the last entry's estimate, and a
        // store-only zip is slightly *larger* than its contents, so clamp.
        if uncompressedSize > 0, compressedSize > 0 {
            let saved = 100 - Int((Double(compressedSize) / Double(uncompressedSize) * 100).rounded())
            if saved > 0 { parts.append("\(saved)% smaller") }
        }
        if isDamaged {
            parts.append("damaged after \(Human.count(entryCount, "entry", plural: "entries"))")
        } else if isTruncated {
            parts.append("showing the first \(Human.count(shownEntryCount, "entry", plural: "entries"))")
        }

        return Human.fields(parts)
    }

    private var entryCount: Int { fileCount + directoryCount + symlinkCount }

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
