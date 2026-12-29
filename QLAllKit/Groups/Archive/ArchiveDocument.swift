import Foundation

public struct ArchiveDocument: Sendable {
    public let roots: [FileNode]
    public let fileCount: Int
    public let directoryCount: Int
    public let symlinkCount: Int
    /// Entries libarchive reports as -1 (size not recorded up front) count 0.
    public let uncompressedSize: Int64
    public let compressedSize: Int64
    public let format: String

    /// Beyond this the outline stops being useful and the walk stops being cheap.
    public static let entryLimit = 20_000
    /// Stream formats decompress every body they skip; a huge `.tar.xz` could take minutes.
    static let listingBudget: Duration = .seconds(4)
    /// A crafted archive can nest thousands deep, and the tree keeps a string per directory.
    static let maxDepth = 64
    static let maxPathBytes = 1024
    /// Rows including synthesised folders: a crafted archive can nest each entry under dozens of its own.
    static let rowLimit = 2 * entryLimit

    public let shownEntryCount: Int
    public private(set) var isTruncated: Bool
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
        // libarchive lists a lone compressed file as one entry called "data".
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

    /// Drops empty components so `a//b` does not invent an unnamed folder.
    private static func bounded(_ path: String) -> String {
        var components = path.split(separator: "/", omittingEmptySubsequences: true)
        if components.count > maxDepth { components = Array(components.suffix(maxDepth)) }
        var joined = components.joined(separator: "/")
        if path.hasSuffix("/") { joined += "/" }
        guard joined.utf8.count > maxPathBytes else { return joined }
        // Keep the tail: the file name is the part worth reading.
        return String(decoding: joined.utf8.suffix(maxPathBytes), as: UTF8.self)
    }

    /// `notes.txt.gz`, not `backup.tar.gz`.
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
    /// `ZIP · 214 files, 18 folders · 4.2 MB on disk, 11.8 MB unpacked · 36%`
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

        // "Space saved", clamped: solid archives can exceed 100% and store-only zips go negative.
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
