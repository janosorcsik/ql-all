import Foundation
import QLAllKit

/// `.ts` is the one extension macOS gets actively wrong.
///
/// The system resolves it to `public.mpeg-2-transport-stream`, which conforms to
/// `public.movie` — so every TypeScript file in a project is, as far as Quick Look
/// is concerned, a video. There is no UTI-level fix: one extension resolves to one
/// preferred type. So we sniff instead.
///
/// A real transport stream is a sequence of fixed-size packets, each starting
/// with the sync byte `0x47`: 188 bytes normally, 192 with the timestamp prefix
/// of an `.m2ts`-style capture, 204 with Reed-Solomon parity. A stream cut from
/// the middle of a broadcast does not start on a packet boundary, so a file
/// whose first two packets do not line up is searched for a run of sync bytes
/// before it is written off as source code. One read of a kilobyte either way.
public enum TransportStreamGuard {

    private static let syncByte: UInt8 = 0x47
    private static let packetSizes = [188, 192, 204]
    /// Sync bytes in a row that make a stream. Source code has a `G` here and
    /// there; four of them exactly a packet apart is not text.
    private static let requiredRun = 4
    private static let sniffLength = 204 + 204 * (requiredRun - 1) + 1

    public static func check(_ url: URL) throws {
        guard url.pathExtension.lowercased() == "ts" else { return }

        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: sniffLength), head.count >= 189 else {
            // Too short to be a stream worth previewing as video.
            throw QLAllError.unsupported("not a transport stream")
        }

        let bytes = [UInt8](head)
        if bytes[0] == syncByte, bytes[188] == syncByte { return }
        if hasSyncRun(bytes) { return }

        throw QLAllError.unsupported("`.ts` is TypeScript here, not MPEG-TS")
    }

    /// Whether `requiredRun` sync bytes sit one packet apart, starting anywhere
    /// in the first packet's worth of data.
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
