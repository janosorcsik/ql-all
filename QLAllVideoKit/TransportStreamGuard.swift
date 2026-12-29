import Foundation
import QLAllKit

/// macOS resolves `.ts` to MPEG-TS (a `public.movie`), so TypeScript files
/// arrive here too; sniff the content to tell them apart.
///
/// MPEG-TS packets start with sync byte `0x47` and are 188 bytes (192 for
/// m2ts timestamps, 204 with Reed-Solomon parity). A stream cut mid-broadcast
/// may not start on a packet boundary, hence the sync-run search.
public enum TransportStreamGuard {

    private static let syncByte: UInt8 = 0x47
    private static let packetSizes = [188, 192, 204]
    /// Source code has a `G` here and there; four exactly a packet apart is not text.
    private static let requiredRun = 4
    private static let sniffLength = 204 + 204 * (requiredRun - 1) + 1

    public static func check(_ url: URL) throws {
        guard url.pathExtension.lowercased() == "ts" else { return }

        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: sniffLength), head.count >= 189 else {
            throw QLAllError.unsupported("not a transport stream")
        }

        let bytes = [UInt8](head)
        if bytes[0] == syncByte, bytes[188] == syncByte { return }
        if hasSyncRun(bytes) { return }

        throw QLAllError.unsupported("`.ts` is TypeScript here, not MPEG-TS")
    }

    private static func hasSyncRun(_ bytes: [UInt8]) -> Bool {
        for size in packetSizes {
            for start in 0..<size {
                let last = start + size * (requiredRun - 1)
                guard last < bytes.count else { break }
                if (0..<requiredRun).allSatisfy({ bytes[start + size * $0] == syncByte }) { return true }
            }
        }
        return false
    }
}
