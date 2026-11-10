import CFFmpeg
import Foundation
import OSLog
import QLAllKit
import os

/// Sends FFmpeg's own diagnostics to the unified log.
///
/// Left alone FFmpeg writes to stderr, and a Quick Look extension has no
/// stderr anybody reads: a damaged stream, an unsupported pixel format or a
/// failed seek would leave no trace. Routed here they land next to the
/// extensions' own lines, so `make logs` shows both.
enum FFmpegLog {

    private static let logger = Logger(subsystem: QLAllLog.subsystem, category: "ffmpeg")

    /// A broken stream repeats the same complaint for every packet, so a line
    /// identical to the previous one is dropped. `AV_LOG_SKIP_REPEATED` would
    /// be the obvious way, but FFmpeg only honours it in its default callback,
    /// which this one replaces.
    private static let lastLine = OSAllocatedUnfairLock(initialState: "")

    /// Installs the callback once per process; later calls are free.
    static func install() { _ = installed }

    private static let installed: Void = {
        // Warnings and worse in release; everything while debugging a file.
        #if DEBUG
        av_log_set_level(AV_LOG_DEBUG)
        #else
        av_log_set_level(AV_LOG_WARNING)
        #endif

        // A C callback captures nothing; it reaches the logger through the
        // statics above. FFmpeg calls it from decoder threads, which is fine:
        // `Logger` is thread-safe and the format buffer is local.
        av_log_set_callback { context, level, format, arguments in
            guard level <= av_log_get_level(), let format, let arguments else { return }
            var line = [CChar](repeating: 0, count: 1024)
            var printPrefix: Int32 = 1
            _ = av_log_format_line2(context, level, format, arguments, &line, Int32(line.count), &printPrefix)
            let bytes = line.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }

            let isRepeat = FFmpegLog.lastLine.withLock { last in
                if last == text { return true }
                last = text
                return false
            }
            guard !isRepeat else { return }

            switch level {
            case ...AV_LOG_ERROR: FFmpegLog.logger.error("\(text, privacy: .public)")
            case ...AV_LOG_WARNING: FFmpegLog.logger.warning("\(text, privacy: .public)")
            case ...AV_LOG_INFO: FFmpegLog.logger.info("\(text, privacy: .public)")
            default: FFmpegLog.logger.debug("\(text, privacy: .public)")
            }
        }
    }()
}
