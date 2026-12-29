import CLibArchive
import Foundation

/// The system libarchive (`/usr/lib/libarchive.2.dylib`); only its headers are vendored
/// in `Vendor/libarchive/` because the SDK omits them.
/// The reader is strictly sequential with no seek-to-name, so each call opens, walks once, and closes.
public enum LibArchive {
    /// Also the step the time budget is checked in: LZMA can turn one block into half a gigabyte.
    private static let blockSize = 64 * 1024

    public struct Entry: Sendable {
        public let path: String
        /// `-1` when the format does not record it up front.
        public let size: Int64
        public let isDirectory: Bool
        public let isSymlink: Bool
        /// `0` when the format carries none.
        public let mode: UInt16
        public let modified: Date?
        public let symlinkTarget: String?
    }

    public struct Listing: Sendable {
        public let entries: [Entry]
        public let isTruncated: Bool
        public let isDamaged: Bool
    }

    /// For stream formats skipping a body means decompressing it, hence `limit` and `deadline`.
    /// A damaged header returns what was read, so a truncated download still lists its start.
    /// `allowRaw` accepts a single compressed file, reported as one entry named `data`.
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

    /// Entries that fail to decompress, exceed `maxEntryBytes`, or aren't reached by
    /// `deadline` are missing from the result. `maxTotalBytes` guards against zip bombs.
    public static func extract(at url: URL, paths: Set<String>,
                               maxEntryBytes: Int = 64 * 1024 * 1024,
                               maxTotalBytes: Int = 512 * 1024 * 1024,
                               deadline: ContinuousClock.Instant = .now + extractBudget) throws -> [String: Data] {
        guard !paths.isEmpty else { return [:] }
        var found: [String: Data] = [:]
        // Names, not a count: duplicate entries would otherwise end the pass early.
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
            return attempted.count == paths.count || total >= maxTotalBytes ? .stop : .skip
        }
        return found
    }

    /// Real files take about a second; only one built to stall gets near this.
    public static let extractBudget: Duration = .seconds(10)


    // MARK: Walking

    private enum Step {
        case skip
        case stop
    }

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
        // Named here: with its filter left out, libarchive would only say "unrecognized".
        if let compression = source.programCompression() {
            throw QLAllError.unsupported("\(compression) compression")
        }

        guard let handle = archive_read_new() else {
            throw QLAllError.malformed("libarchive: could not allocate a reader")
        }
        defer { archive_read_free(handle) }

        // Not `filter_all`: for zstd, lz4, lzop, grzip and lrzip libarchive runs an external
        // program from PATH, which an extension must not do. Non-OK means the same.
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
            // Raw only here: elsewhere any non-archive would list as one entry instead of failing.
            archive_read_support_format_tar(handle)
            archive_read_support_format_cpio(handle)
            archive_read_support_format_raw(handle)
        } else {
            // Not `format_all`: its mtree reader claims plain text and lists its words as entries.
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
            // As `format_all` does: readers built without a library leave a harmless warning.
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
            // Before the skip: behind a stream filter, skipping means decompressing.
            if step == .stop { return true }
            // After a read too: one that gave up on an oversized entry left the body unread.
            if try !skipBody(handle, deadline: deadline) { return false }
        }
    }

    /// `ARCHIVE_FORMAT_RAR_V5`, missing from the vendored 3.3 header.
    private static let rar5Format: Int32 = 0x100000

    /// Returns `false` when `deadline` passed first.
    private static func skipBody(_ handle: OpaquePointer, deadline: ContinuousClock.Instant) throws -> Bool {
        // Without a stream filter (zip, 7z, plain tar) the format's skip is a seek.
        guard archive_filter_count(handle) > 1,
              archive_format(handle) & ARCHIVE_FORMAT_BASE_MASK != ARCHIVE_FORMAT_RAW else {
            archive_read_data_skip(handle)
            return true
        }
        // Behind gzip, xz etc. the body is decompressed anyway; block by block lets us check the clock.
        var block: UnsafeRawPointer?
        var size = 0
        var offset: Int64 = 0
        while true {
            let status = archive_read_data_block(handle, &block, &size, &offset)
            if status == ARCHIVE_EOF { return true }
            guard status == ARCHIVE_OK || status == ARCHIVE_WARN else {
                // Let the next header decide whether the archive is still usable.
                archive_read_data_skip(handle)
                return true
            }
            try Task.checkCancellation()
            if ContinuousClock.now >= deadline { return false }
        }
    }

    /// Our own byte source, because one libarchive call can decompress gigabytes (solid 7z/RAR);
    /// every byte passes through `read`, where the budget and cancellation are enforced.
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

        /// Magic bytes of compressions libarchive only reads via an external program. Text magics
        /// are matched as fully as libarchive does: a tar starts with a file name, which may be `LRZI`.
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
            // Seek and skip keep a zip or 7z listing from reading bodies.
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

        /// Never past EOF, or a cut-off archive would end cleanly instead of reading as damaged.
        /// Zero makes libarchive read its way forward.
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
        // archive_entry_pathname can return NULL for names the locale cannot represent.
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

    /// libarchive only distinguishes encrypted from damaged in its message text.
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
