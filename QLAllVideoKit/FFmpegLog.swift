import CFFmpeg
import Foundation
import OSLog
import QLAllKit
import os

/// Sends FFmpeg's diagnostics to the unified log; an extension's stderr goes nowhere.
enum FFmpegLog {

    private static let logger = Logger(subsystem: QLAllLog.subsystem, category: "ffmpeg")

    /// Drops repeated lines: `AV_LOG_SKIP_REPEATED` only works in FFmpeg's
    /// default callback, which this one replaces.
    private static let lastLine = OSAllocatedUnfairLock(initialState: "")

    static func install() { _ = installed }

    private static let installed: Void = {
        #if DEBUG
        av_log_set_level(AV_LOG_DEBUG)
        #else
        av_log_set_level(AV_LOG_WARNING)
        #endif

        // Called from decoder threads; `Logger` is thread-safe and the buffer is local.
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
