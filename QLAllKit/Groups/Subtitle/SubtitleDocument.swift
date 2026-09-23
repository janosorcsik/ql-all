import Foundation
import SwiftSubtitles

/// A parsed subtitle file, flattened into something `Sendable` that both the
/// preview (AppKit, main actor) and the thumbnail (CoreText, background) can
/// consume.
///
/// Parsing goes through `SwiftSubtitles` (MIT), which covers SRT, VTT, SBV,
/// LRC, TTML, CSV, MicroDVD `.sub`, SubStation Alpha `.ssa` and Advanced SSA
/// `.ass`. We decode the bytes ourselves first, because the library assumes it
/// is handed a `String` and subtitle files in the wild are frequently
/// windows-1252 or UTF-16 rather than UTF-8 - our `TextFileReader` sniffs all
/// of those and strips the BOM.
public struct SubtitleDocument: Sendable {
    /// One cue.
    public struct Entry: Sendable {
        public let index: Int
        public let start: Double
        public let end: Double
        public let startText: String
        public let endText: String
        public let text: String
        public let speaker: String?

        /// `00:01:12,340 → 00:01:15,110`, ready for the timing column.
        public var rangeText: String { "\(startText) → \(endText)" }
    }

    public let entries: [Entry]
    /// Format name a person would use, e.g. `SubRip`. Shown in the header line.
    public let format: String
    public let encoding: String.Encoding

    /// Subtitle files are text; anything past a few megabytes is not a
    /// subtitle, it is a mislabelled dump.
    public static let sizeLimit = 8 * 1024 * 1024

    /// End timestamp of the last cue - a decent proxy for the runtime of the
    /// media the file belongs to.
    public var duration: Double { entries.lazy.map(\.end).max() ?? 0 }

    public init(url: URL) throws {
        let data = try TextFileReader.data(at: url, limit: Self.sizeLimit)
        let (text, encoding) = try TextFileReader.decode(data, legacy: .windowsCP1252)
        self.encoding = encoding

        let ext = url.pathExtension.lowercased()
        self.format = Self.formatName(ext)

        let parsed: Subtitles
        do {
            parsed = try Subtitles(content: text, expectedExtension: ext)
        } catch {
            throw QLAllError.malformed("\(ext.uppercased()): \(error.localizedDescription)")
        }

        guard !parsed.cues.isEmpty else { throw QLAllError.empty }

        // `position` is the number written in the file. It is optional (VTT and
        // LRC usually omit it) and it is not always sequential, so fall back to
        // the ordinal - the column is there to help the eye scan, not to be
        // authoritative.
        self.entries = parsed.cues.enumerated().map { offset, cue in
            Entry(
                index: cue.position ?? (offset + 1),
                start: cue.startTimeInSeconds,
                end: cue.endTimeInSeconds,
                startText: cue.startTime.text,
                endText: cue.endTime.text,
                text: Self.flatten(cue.text),
                speaker: cue.speaker
            )
        }
    }

    /// Cues are multi-line by design (two lines is the broadcast convention).
    /// The table shows one row per cue, so join the lines with a middle dot
    /// rather than letting the row grow or the text get clipped mid-sentence.
    static func flatten(_ text: String) -> String {
        let lines = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.joined(separator: " · ")
    }
}

// MARK: - Formatting

public extension SubtitleDocument {
    /// `1:47:22` / `4:31`, matching the transport bar in the video group.
    static func timecode(_ seconds: Double) -> String {
        guard let seconds = seconds.plausibleSeconds else { return "0:00" }
        let total = Int(seconds.rounded())
        let (h, m, s) = (total / 3600, (total % 3600) / 60, total % 60)
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%d:%02d", m, s)
    }

    /// `SubRip · 842 cues · 1:47:22`
    var summary: String {
        var fields = [format, Human.count(entries.count, "cue")]
        if duration > 0 { fields.append(Self.timecode(duration)) }
        return Human.fields(fields)
    }

    /// The name people know the format by, rather than its extension in caps.
    static func formatName(_ ext: String) -> String {
        switch ext {
        case "srt": return "SubRip"
        case "vtt": return "WebVTT"
        case "ass": return "Advanced SubStation"
        case "ssa": return "SubStation Alpha"
        case "sbv": return "YouTube SBV"
        case "sub": return "MicroDVD"
        case "lrc": return "Lyrics"
        case "ttml", "dfxp", "xml": return "TTML"
        default: return ext.uppercased()
        }
    }
}
