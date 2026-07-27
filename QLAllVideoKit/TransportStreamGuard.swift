import Foundation
import QLAllKit

/// `.ts` is the one extension macOS gets actively wrong.
///
/// The system resolves it to `public.mpeg-2-transport-stream`, which conforms to
/// `public.movie` — so every TypeScript file in a project is, as far as Quick Look
/// is concerned, a video. There is no UTI-level fix: one extension resolves to one
/// preferred type. So we sniff instead.
///
/// A real transport stream is a sequence of 188-byte packets, each starting with
/// the sync byte `0x47`. Checking the first two sync positions is enough to tell
/// `main.ts` from a recording, and costs one 377-byte read.
public enum TransportStreamGuard {

    public static func check(_ url: URL) throws {
        guard url.pathExtension.lowercased() == "ts" else { return }

        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 377), head.count >= 189 else {
            // Too short to be a stream worth previewing as video.
            throw QLAllError.unsupported("not a transport stream")
        }

        let bytes = [UInt8](head)
        if bytes[0] == 0x47, bytes[188] == 0x47 { return }

        throw QLAllError.unsupported("`.ts` is TypeScript here, not MPEG-TS")
    }
}
