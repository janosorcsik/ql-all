import CLibArchive
import Foundation

/// A thin Swift face on the system libarchive.
///
/// macOS ships `/usr/lib/libarchive.2.dylib` and the SDK carries its linker
/// stub, so this costs the bundle nothing: no vendored binary, no SPM package,
/// no `dlopen` dance. Only the two public headers are vendored (see
/// `Vendor/libarchive/`), because the SDK omits them.
///
/// libarchive's reader is strictly sequential — you walk headers forward and
/// may read the body of the entry you are currently standing on. There is no
/// seek-to-name. Every function here therefore opens the file, walks once, and
/// closes. For an EPUB that means two passes (find `container.xml`, then the
/// OPF and its neighbours), which is nothing for a file of this size and keeps
/// the API honest about what the library can actually do.
///
/// The archive is opened with *all* formats and *all* filters enabled, so the
/// same code reads zip, 7z, rar, tar and every compressed tar variant. The
/// only gate on what we handle is the UTI list in the extension's Info.plist.
public enum LibArchive {
    /// Read block size handed to libarchive. 256 KB is comfortably above the
    /// point where syscall overhead matters and well below anything that would
    /// bother a Quick Look extension's memory budget.
    private static let blockSize = 256 * 1024

    /// One header record from the archive.
    public struct Entry: Sendable {
        public let path: String
        /// Uncompressed size in bytes. `-1` when the archive does not record
        /// it up front (some streamed formats).
        public let size: Int64
        public let isDirectory: Bool
        public let isSymlink: Bool
        /// POSIX mode bits, or `0` when the format carries none.
        public let mode: UInt16
        public let modified: Date?
        public let symlinkTarget: String?
    }

    /// Everything the archive declares, without reading any file bodies.
    public static func list(at url: URL) throws -> [Entry] {
        var entries: [Entry] = []
        try walk(url) { entry, _ in
            entries.append(entry)
            return .skip
        }
        return entries
    }

    /// Pull a known set of paths out in a single pass.
    ///
    /// Returns only the paths that were actually found, so the caller can tell
    /// a missing file from an empty one.
    public static func extract(at url: URL, paths: Set<String>) throws -> [String: Data] {
        guard !paths.isEmpty else { return [:] }
        var found: [String: Data] = [:]
        try walk(url) { entry, read in
            guard paths.contains(entry.path) else { return .skip }
            found[entry.path] = try read()
            // Stop as soon as the last wanted path is in hand rather than
            // dragging the reader through the rest of the archive.
            return found.count == paths.count ? .stop : .skip
        }
        return found
    }

    /// Pull the first entry whose path satisfies `predicate`.
    public static func extractFirst(
        at url: URL,
        where predicate: (String) -> Bool
    ) throws -> (path: String, data: Data)? {
        var result: (String, Data)?
        try walk(url) { entry, read in
            guard !entry.isDirectory, predicate(entry.path) else { return .skip }
            result = (entry.path, try read())
            return .stop
        }
        return result
    }

    // MARK: Walking

    private enum Step {
        case skip
        case stop
    }

    /// Open, iterate headers, close. The `body` closure is handed the header
    /// plus a lazy reader for that entry's contents; if it never calls the
    /// reader, the data blocks are skipped without being decompressed.
    private static func walk(
        _ url: URL,
        body: (Entry, () throws -> Data) throws -> Step
    ) throws {
        guard let handle = archive_read_new() else {
            throw QLAllError.malformed("libarchive: could not allocate a reader")
        }
        defer { archive_read_free(handle) }

        archive_read_support_filter_all(handle)
        archive_read_support_format_all(handle)

        let opened = url.path.withCString { path in
            archive_read_open_filename(handle, path, blockSize)
        }
        guard opened == ARCHIVE_OK else {
            throw QLAllError.malformed(errorText(handle) ?? "libarchive: could not open the archive")
        }
        defer { archive_read_close(handle) }

        while true {
            var raw: OpaquePointer?
            let status = archive_read_next_header(handle, &raw)
            if status == ARCHIVE_EOF { return }
            guard status == ARCHIVE_OK || status == ARCHIVE_WARN, let raw else {
                throw QLAllError.malformed(errorText(handle) ?? "libarchive: damaged entry header")
            }

            let entry = makeEntry(raw)
            var consumed = false
            let step = try body(entry) {
                consumed = true
                return try readData(handle, expecting: entry.size)
            }
            if !consumed {
                archive_read_data_skip(handle)
            }
            if step == .stop { return }
        }
    }

    private static func makeEntry(_ raw: OpaquePointer) -> Entry {
        // archive_entry_pathname can return NULL for entries with a name the
        // current locale cannot represent; the UTF-8 accessor is the safer
        // first choice and the plain one is the fallback.
        let path: String
        if let utf8 = archive_entry_pathname_utf8(raw) {
            path = String(cString: utf8)
        } else if let raw8 = archive_entry_pathname(raw) {
            path = String(cString: raw8)
        } else {
            path = ""
        }

        let filetype = archive_entry_filetype(raw)
        let isDirectory = (filetype & S_IFMT) == S_IFDIR
        let isSymlink = (filetype & S_IFMT) == S_IFLNK

        var target: String?
        if isSymlink, let raw8 = archive_entry_symlink(raw) {
            target = String(cString: raw8)
        }

        var modified: Date?
        if archive_entry_mtime_is_set(raw) != 0 {
            modified = Date(timeIntervalSince1970: TimeInterval(archive_entry_mtime(raw)))
        }

        return Entry(
            path: path,
            size: archive_entry_size_is_set(raw) != 0 ? archive_entry_size(raw) : -1,
            isDirectory: isDirectory,
            isSymlink: isSymlink,
            mode: UInt16(archive_entry_perm(raw)),
            modified: modified,
            symlinkTarget: target
        )
    }

    private static func readData(_ handle: OpaquePointer, expecting size: Int64) throws -> Data {
        var data = Data()
        if size > 0 {
            data.reserveCapacity(Int(min(size, 64 * 1024 * 1024)))
        }
        var buffer = [UInt8](repeating: 0, count: blockSize)
        while true {
            let read = buffer.withUnsafeMutableBytes { raw in
                archive_read_data(handle, raw.baseAddress, raw.count)
            }
            if read == 0 { break }
            if read < 0 {
                throw QLAllError.malformed(errorText(handle) ?? "libarchive: read failed")
            }
            data.append(contentsOf: buffer[0..<read])
        }
        return data
    }

    private static func errorText(_ handle: OpaquePointer) -> String? {
        guard let raw = archive_error_string(handle) else { return nil }
        let text = String(cString: raw)
        return text.isEmpty ? nil : "libarchive: \(text)"
    }
}
