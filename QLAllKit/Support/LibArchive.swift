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

    /// What `list` found, and why it stopped if it stopped early.
    public struct Listing: Sendable {
        public let entries: [Entry]
        /// More entries exist than `limit`, or the deadline passed.
        public let isTruncated: Bool
        /// A damaged header ended the walk after some entries were read.
        public let isDamaged: Bool
    }

    /// Headers the archive declares, without reading any file bodies.
    ///
    /// Stops after `limit` entries or at `deadline`, whichever comes first:
    /// for stream formats (`.tar.xz`, `.deb`) skipping a body means
    /// decompressing it, so walking a 50 GB tarball to the end is not an
    /// option. A damaged header after the first entry returns what was read
    /// rather than nothing — a truncated download still lists its start.
    ///
    /// `allowRaw` also accepts a single compressed file (`notes.txt.gz`),
    /// which libarchive reports as one entry named `data`.
    public static func list(at url: URL, limit: Int, deadline: ContinuousClock.Instant,
                            allowRaw: Bool = false) throws -> Listing {
        var entries: [Entry] = []
        var truncated = false
        do {
            try walk(url, allowRaw: allowRaw) { entry, _ in
                if entries.count >= limit || ContinuousClock.now >= deadline {
                    truncated = true
                    return .stop
                }
                if entries.count % 256 == 0 { try Task.checkCancellation() }
                entries.append(entry)
                return .skip
            }
        } catch is QLAllError where !entries.isEmpty {
            return Listing(entries: entries, isTruncated: truncated, isDamaged: true)
        }
        return Listing(entries: entries, isTruncated: truncated, isDamaged: false)
    }

    /// Pull a known set of paths out in a single pass.
    ///
    /// Returns only the paths that were actually found and read, so the
    /// caller can tell a missing file from an empty one. An entry that fails
    /// to decompress (a CRC error, an unsupported method) or inflates past
    /// `maxEntryBytes` is treated as missing instead of failing the whole
    /// pass. `maxTotalBytes` bounds everything held at once: a small archive
    /// can decompress to gigabytes.
    public static func extract(at url: URL, paths: Set<String>,
                               maxEntryBytes: Int = 64 * 1024 * 1024,
                               maxTotalBytes: Int = 512 * 1024 * 1024) throws -> [String: Data] {
        guard !paths.isEmpty else { return [:] }
        var found: [String: Data] = [:]
        var attempted = 0
        var total = 0
        try walk(url) { entry, read in
            guard paths.contains(entry.path) else { return .skip }
            attempted += 1
            let budget = min(maxEntryBytes, maxTotalBytes - total)
            if budget > 0, let data = try? read(budget) {
                found[entry.path] = data
                total += data.count
            }
            try Task.checkCancellation()
            // Stop as soon as the last wanted path is in hand rather than
            // dragging the reader through the rest of the archive.
            return attempted == paths.count || total >= maxTotalBytes ? .stop : .skip
        }
        return found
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
        allowRaw: Bool = false,
        body: (Entry, (_ maxBytes: Int) throws -> Data) throws -> Step
    ) throws {
        guard let handle = archive_read_new() else {
            throw QLAllError.malformed("libarchive: could not allocate a reader")
        }
        defer { archive_read_free(handle) }

        archive_read_support_filter_all(handle)
        if allowRaw {
            // A lone compressed stream: a tar or cpio if it turns out to hold
            // one, otherwise the single file. Not `format_all`: its mtree
            // reader claims ordinary text as an mtree spec and lists the
            // file's words as entries. `format_all` leaves raw out on purpose
            // everywhere else — with it, anything that is not an archive
            // would list as one entry instead of failing.
            archive_read_support_format_tar(handle)
            archive_read_support_format_cpio(handle)
            archive_read_support_format_raw(handle)
        } else {
            archive_read_support_format_all(handle)
        }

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
            let step = try body(entry) { maxBytes in
                consumed = true
                return try readData(handle, expecting: entry.size, maxBytes: maxBytes)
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

    private static func readData(_ handle: OpaquePointer, expecting size: Int64, maxBytes: Int) throws -> Data {
        if size > maxBytes {
            throw QLAllError.fileTooLarge(actual: Int(clamping: size), limit: maxBytes)
        }
        var data = Data()
        if size > 0 {
            data.reserveCapacity(Int(size))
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
            // The declared size is only a claim; count what actually arrives.
            guard read <= maxBytes - data.count else {
                throw QLAllError.fileTooLarge(actual: data.count + read, limit: maxBytes)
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
