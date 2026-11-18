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
/// The archive is opened with every format the app claims and every filter
/// the library decodes itself enabled, so the same code reads zip, 7z, rar,
/// tar and the compressed tar variants. The only other gate on what we
/// handle is the UTI list in the extension's Info.plist.
public enum LibArchive {
    /// Read block size handed to libarchive. 64 KB is still above the point
    /// where syscall overhead matters (a 1.3 GB `.tar.gz` lists no slower
    /// than with 256 KB), and it is the step the time budget is checked in:
    /// LZMA can turn one such block into half a gigabyte.
    private static let blockSize = 64 * 1024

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
    /// option. The deadline holds inside a body too, not only between
    /// headers. A damaged header after the first entry returns what was read
    /// rather than nothing — a truncated download still lists its start.
    ///
    /// `allowRaw` also accepts a single compressed file (`notes.txt.gz`),
    /// which libarchive reports as one entry named `data`.
    public static func list(at url: URL, limit: Int, deadline: ContinuousClock.Instant,
                            allowRaw: Bool = false) throws -> Listing {
        var entries: [Entry] = []
        var truncated = false
        do {
            let finished = try walk(url, allowRaw: allowRaw, deadline: deadline) { entry, _ in
                if entries.count >= limit || ContinuousClock.now >= deadline {
                    truncated = true
                    return .stop
                }
                if entries.count % 256 == 0 { try Task.checkCancellation() }
                entries.append(entry)
                return .skip
            }
            if !finished { truncated = true }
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
    /// can decompress to gigabytes. `deadline` bounds the walk the same way
    /// it does for `list`; whatever was not reached by then is missing.
    public static func extract(at url: URL, paths: Set<String>,
                               maxEntryBytes: Int = 64 * 1024 * 1024,
                               maxTotalBytes: Int = 512 * 1024 * 1024,
                               deadline: ContinuousClock.Instant = .now + extractBudget) throws -> [String: Data] {
        guard !paths.isEmpty else { return [:] }
        var found: [String: Data] = [:]
        // Names, not a count: two entries with the same wanted name would
        // otherwise end the pass before the other wanted paths were reached.
        var attempted = Set<String>()
        var total = 0
        try walk(url, deadline: deadline) { entry, read in
            try Task.checkCancellation()
            if ContinuousClock.now >= deadline { return .stop }
            guard paths.contains(entry.path), attempted.insert(entry.path).inserted else { return .skip }
            let budget = min(maxEntryBytes, maxTotalBytes - total)
            if budget > 0, let data = try? read(budget) {
                found[entry.path] = data
                total += data.count
            }
            // Stop as soon as the last wanted path is in hand rather than
            // dragging the reader through the rest of the archive.
            return attempted.count == paths.count || total >= maxTotalBytes ? .stop : .skip
        }
        return found
    }

    /// Wall-clock budget for one `extract` pass unless the caller sets its
    /// own. Inflating a few hundred megabytes of wanted entries takes about a
    /// second; only a file built to stall (a stream archive in a book's
    /// clothes, entries that inflate to gigabytes) gets anywhere near this.
    public static let extractBudget: Duration = .seconds(10)


    // MARK: Walking

    private enum Step {
        case skip
        case stop
    }

    /// Open, iterate headers, close. The `body` closure is handed the header
    /// plus a lazy reader for that entry's contents; whatever it leaves
    /// unread is skipped.
    ///
    /// Returns `false` when `deadline` passed before the walk was over.
    @discardableResult
    private static func walk(
        _ url: URL,
        allowRaw: Bool = false,
        deadline: ContinuousClock.Instant,
        body: (Entry, (_ maxBytes: Int) throws -> Data) throws -> Step
    ) throws -> Bool {
        let source = try Source(url: url, deadline: deadline)
        // libarchive holds the source unretained: keep it until the reader
        // is freed (defers run last-declared first).
        defer { withExtendedLifetime(source) {} }
        // Named here, because with its filter left out below libarchive
        // would only call the file unrecognized.
        if let compression = source.programCompression() {
            throw QLAllError.unsupported("\(compression) compression")
        }

        guard let handle = archive_read_new() else {
            throw QLAllError.malformed("libarchive: could not allocate a reader")
        }
        defer { archive_read_free(handle) }

        // The filters the system library decodes itself, in `filter_all`'s
        // order. Not `filter_all`: for zstd, lz4, lzop, grzip and lrzip the
        // library has no code of its own and runs the program of that name
        // from PATH, and an extension must not run programs on a file it was
        // merely shown. Anything but OK is how a filter says it would do the
        // same.
        let filters = [
            archive_read_support_filter_bzip2, archive_read_support_filter_compress,
            archive_read_support_filter_gzip, archive_read_support_filter_lzip,
            archive_read_support_filter_lzma, archive_read_support_filter_xz,
            archive_read_support_filter_rpm,
        ]
        guard filters.allSatisfy({ $0(handle) == ARCHIVE_OK }) else {
            throw QLAllError.unsupported("a compression this Mac's libarchive lacks")
        }
        if allowRaw {
            // A lone compressed stream: a tar or cpio if it turns out to hold
            // one, otherwise the single file. Raw is left out everywhere
            // else — with it, anything that is not an archive would list as
            // one entry instead of failing.
            archive_read_support_format_tar(handle)
            archive_read_support_format_cpio(handle)
            archive_read_support_format_raw(handle)
        } else {
            // Every format the app claims, by name and in `format_all`'s
            // order. Not `format_all` itself: it adds mtree, whose reader
            // claims ordinary text as a file-system spec and lists the
            // file's words as entries, and warc, which nothing here claims.
            archive_read_support_format_ar(handle)
            archive_read_support_format_cpio(handle)
            archive_read_support_format_empty(handle)
            archive_read_support_format_lha(handle)
            archive_read_support_format_tar(handle)
            archive_read_support_format_xar(handle)
            archive_read_support_format_7zip(handle)
            archive_read_support_format_cab(handle)
            archive_read_support_format_rar(handle)
            archive_read_support_format_by_code(handle, rar5Format)
            archive_read_support_format_iso9660(handle)
            archive_read_support_format_zip(handle)
            // As `format_all` does: a reader that is built without one of
            // its libraries leaves a warning behind that is nobody's error.
            archive_clear_error(handle)
        }

        guard source.open(handle) == ARCHIVE_OK else {
            if try source.gaveUp() { return false }
            throw failure(errorText(handle), fallback: "libarchive: could not open the archive")
        }
        defer { archive_read_close(handle) }

        while true {
            var raw: OpaquePointer?
            let status = archive_read_next_header(handle, &raw)
            if status == ARCHIVE_EOF { return true }
            guard status == ARCHIVE_OK || status == ARCHIVE_WARN, let raw else {
                if try source.gaveUp() { return false }
                throw failure(errorText(handle), fallback: "libarchive: damaged entry header")
            }

            let entry = makeEntry(raw)
            let step = try body(entry) { maxBytes in
                try readData(handle, expecting: entry.size, maxBytes: maxBytes)
            }
            // Before the skip, not after: behind a stream filter, skipping
            // the body the caller just declined means decompressing it.
            if step == .stop { return true }
            // After a read as well: one that gave up on an oversized entry
            // has left the body where it was.
            if try !skipBody(handle, deadline: deadline) { return false }
        }
    }

    /// RAR 5, which the vendored 3.3 header has no name for; the system
    /// library does (`ARCHIVE_FORMAT_RAR_V5`).
    private static let rar5Format: Int32 = 0x100000

    /// Moves past the body of the entry the reader is standing on. Returns
    /// `false` when `deadline` passed first.
    private static func skipBody(_ handle: OpaquePointer, deadline: ContinuousClock.Instant) throws -> Bool {
        // With no stream filter (zip, 7z, a plain tar) the format's own skip
        // is a seek, and a raw stream's is nothing at all; reading in their
        // place would decompress what skipping leaves alone.
        guard archive_filter_count(handle) > 1,
              archive_format(handle) & ARCHIVE_FORMAT_BASE_MASK != ARCHIVE_FORMAT_RAW else {
            archive_read_data_skip(handle)
            return true
        }
        // Behind gzip, xz and the like there is nothing to seek over: the
        // body is decompressed either way. Doing it a block at a time is the
        // same work, with the clock and cancellation looked at in between.
        var block: UnsafeRawPointer?
        var size = 0
        var offset: Int64 = 0
        while true {
            let status = archive_read_data_block(handle, &block, &size, &offset)
            if status == ARCHIVE_EOF { return true }
            guard status == ARCHIVE_OK || status == ARCHIVE_WARN else {
                // An unreadable body: leave it to the format's skip, and to
                // the next header to say whether the archive is still usable.
                archive_read_data_skip(handle)
                return true
            }
            try Task.checkCancellation()
            if ContinuousClock.now >= deadline { return false }
        }
    }

    /// The file, as libarchive's byte source.
    ///
    /// libarchive would open the file itself, but then nothing can stop it
    /// in the middle of a call: one header read or one skip can decompress
    /// gigabytes inside the format's own code (a solid 7z or RAR, a zip
    /// entry whose length is only known at its end). Every byte it sees
    /// comes through `read`, so that is where the budget and cancellation
    /// hold whatever the format is doing.
    private final class Source {
        private let descriptor: Int32
        private let size: Int64
        private let block: UnsafeMutableRawPointer
        private let deadline: ContinuousClock.Instant
        private var stopped = false

        init(url: URL, deadline: ContinuousClock.Instant) throws {
            descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
            guard descriptor >= 0 else {
                throw QLAllError.malformed("libarchive: could not open the archive")
            }
            var info = stat()
            size = fstat(descriptor, &info) == 0 ? Int64(info.st_size) : 0
            block = .allocate(byteCount: blockSize, alignment: 16)
            self.deadline = deadline
        }

        deinit {
            close(descriptor)
            block.deallocate()
        }

        /// Compressions libarchive only reads by running a program, by the
        /// bytes their streams open with. The text ones are spelled out as
        /// far as libarchive itself checks them: a tar starts with its first
        /// file's name, and a file may well be called `LRZI`.
        private static let programCompressions: [(magic: [UInt8], name: String)] = {
            var known: [(magic: [UInt8], name: String)] = [
                ([0x28, 0xB5, 0x2F, 0xFD], "Zstandard"),
                ([0x04, 0x22, 0x4D, 0x18], "LZ4"),
                ([0x02, 0x21, 0x4C, 0x18], "LZ4"),
                ([0x89, 0x4C, 0x5A, 0x4F, 0x00, 0x0D, 0x0A, 0x1A, 0x0A], "LZO"),
                // "GRZipII", NUL, 2, 4, ":)"
                ([0x47, 0x52, 0x5A, 0x69, 0x70, 0x49, 0x49, 0x00, 0x02, 0x04, 0x3A, 0x29], "GRZip"),
            ]
            // "LRZI", major version 0, minor version 6 to 10.
            for minor: UInt8 in 6...10 {
                known.append(([0x4C, 0x52, 0x5A, 0x49, 0x00, minor], "LRZip"))
            }
            return known
        }()

        /// The name of the program-only compression the file opens with.
        func programCompression() -> String? {
            let count = pread(descriptor, block, 16, 0)
            guard count > 0 else { return nil }
            let start = UnsafeRawBufferPointer(start: block, count: count)
            return Self.programCompressions.first { start.starts(with: $0.magic) }?.name
        }

        /// `true` when the failure libarchive just reported was this source
        /// refusing to go on at the deadline; throws when it was cancellation.
        func gaveUp() throws -> Bool {
            guard stopped else { return false }
            try Task.checkCancellation()
            return true
        }

        func open(_ handle: OpaquePointer) -> Int32 {
            archive_read_set_callback_data(handle, Unmanaged.passUnretained(self).toOpaque())
            archive_read_set_read_callback(handle) { _, source, buffer in
                guard let source, let buffer else { return -1 }
                return Unmanaged<Source>.fromOpaque(source).takeUnretainedValue().read(into: buffer)
            }
            // Seek and skip are what keep a zip or 7z listing from reading
            // the bodies at all.
            archive_read_set_skip_callback(handle) { _, source, request in
                guard let source else { return 0 }
                return Unmanaged<Source>.fromOpaque(source).takeUnretainedValue().skip(request)
            }
            archive_read_set_seek_callback(handle) { _, source, offset, whence in
                guard let source else { return Int64(ARCHIVE_FATAL) }
                let descriptor = Unmanaged<Source>.fromOpaque(source).takeUnretainedValue().descriptor
                let position = lseek(descriptor, offset, whence)
                return position < 0 ? Int64(ARCHIVE_FATAL) : position
            }
            return archive_read_open1(handle)
        }

        /// Never past the end of the file: `lseek` would go there happily,
        /// and a cut-off archive would then end cleanly instead of being
        /// seen as damaged. Zero makes libarchive read its way forward.
        private func skip(_ request: Int64) -> Int64 {
            let position = lseek(descriptor, 0, SEEK_CUR)
            guard position >= 0, request <= size - position,
                  lseek(descriptor, request, SEEK_CUR) >= 0 else { return 0 }
            return request
        }

        private func read(into buffer: UnsafeMutablePointer<UnsafeRawPointer?>) -> Int {
            if stopped || Task.isCancelled || ContinuousClock.now >= deadline {
                stopped = true
                return -1
            }
            buffer.pointee = UnsafeRawPointer(block)
            while true {
                let count = Darwin.read(descriptor, block, blockSize)
                if count >= 0 || errno != EINTR { return count }
            }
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
                throw failure(errorText(handle), fallback: "libarchive: read failed")
            }
            // The declared size is only a claim; count what actually arrives.
            guard read <= maxBytes - data.count else {
                throw QLAllError.fileTooLarge(actual: data.count + read, limit: maxBytes)
            }
            data.append(contentsOf: buffer[0..<read])
        }
        return data
    }

    /// What a libarchive failure means to the person looking at the panel.
    /// A locked archive is not a damaged one, and libarchive only tells the
    /// two apart in its message: "Passphrase required for this entry",
    /// "The archive header is encrypted", "Encryption is not supported".
    static func failure(_ message: String?, fallback: String) -> QLAllError {
        guard let message else { return .malformed(fallback) }
        let lowered = message.lowercased()
        if lowered.contains("encrypt") || lowered.contains("passphrase") {
            return .protected(nil)
        }
        return .malformed(message)
    }

    private static func errorText(_ handle: OpaquePointer) -> String? {
        guard let raw = archive_error_string(handle) else { return nil }
        let text = String(cString: raw)
        return text.isEmpty ? nil : "libarchive: \(text)"
    }
}
