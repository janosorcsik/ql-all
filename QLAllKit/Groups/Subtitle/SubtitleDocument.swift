import Foundation
import SwiftSubtitles

/// Bytes are decoded by `TextFileReader` before `SwiftSubtitles` sees them:
/// the library expects a `String`, and real files are often CP1252 or UTF-16.
public struct SubtitleDocument: Sendable {
    public struct Entry: Sendable {
        public let index: Int
        public let start: Double
        public let end: Double
        public let startText: String
        public let endText: String
        public let text: String
        public let styles: [Style]
        public let speaker: String?

        public var rangeText: String { "\(startText) → \(endText)" }
    }

    public struct Style: Sendable, Equatable {
        public struct Traits: OptionSet, Sendable, Hashable {
            public let rawValue: UInt8
            public init(rawValue: UInt8) { self.rawValue = rawValue }

            public static let italic = Traits(rawValue: 1 << 0)
            public static let bold = Traits(rawValue: 1 << 1)
            public static let underline = Traits(rawValue: 1 << 2)
        }

        /// UTF-16 offsets into `Entry.text`.
        public let range: Range<Int>
        public let traits: Traits
    }

    public let entries: [Entry]
    /// e.g. `SubRip`.
    public let format: String
    public let encoding: String.Encoding
    public let isTruncated: Bool

    public static let sizeLimit = 8 * 1024 * 1024
    /// A day of live captions is under 50k; minimal cues pack a million into
    /// the size limit.
    public static let cueLimit = 50_000
    /// One LRC lyric repeats in every cue its line has a time tag for.
    static let textLimit = 1_000

    /// Last cue's end: a proxy for the media's runtime.
    public var duration: Double { entries.lazy.map(\.end).max() ?? 0 }

    public init(url: URL) throws {
        let data = try TextFileReader.data(at: url, limit: Self.sizeLimit)
        let (text, encoding) = try TextFileReader.decode(data, legacy: .windowsCP1252)
        self.encoding = encoding

        let ext = url.pathExtension.lowercased()
        self.format = Self.formatName(ext)

        // The library traps on times it cannot represent and stalls on long
        // runs of digits, so it is never shown the file as written.
        guard let safe = try SubtitleSanitizer.sanitize(text, format: ext) else {
            throw QLAllError.unsupported(ext.uppercased())
        }
        try Task.checkCancellation()

        let parsed: Subtitles
        do {
            // MicroDVD counts frames; a file that states its rate is timed by it.
            parsed = try safe.frameRate.map { try Subtitles.Coder.SUB(framerate: $0).decode(safe.text) }
                ?? Subtitles(content: safe.text, expectedExtension: ext)
        } catch {
            throw QLAllError.malformed("\(ext.uppercased()): \(error.localizedDescription)")
        }

        guard !parsed.cues.isEmpty else { throw QLAllError.empty }
        self.isTruncated = safe.isTruncated || parsed.cues.count > Self.cueLimit

        // `position` is optional (VTT and LRC usually omit it); fall back to the ordinal.
        self.entries = parsed.cues.prefix(Self.cueLimit).enumerated().map { offset, cue in
            let raw = ext == "ass" || ext == "ssa"
                ? cue.text.replacingOccurrences(of: SubtitleSanitizer.commaStandIn, with: ",")
                : cue.text
            let (text, styles) = SubtitleMarkup.styled(raw, format: ext)
            return Entry(
                index: cue.position ?? (offset + 1),
                start: cue.startTimeInSeconds,
                end: cue.endTimeInSeconds,
                startText: cue.startTime.text,
                endText: cue.endTime.text,
                text: text,
                styles: styles,
                speaker: cue.speaker
            )
        }
    }

    static let lineSeparator = " · "

    /// Joins a cue's lines into one row; reads only `textLimit` characters.
    static func flatten(_ text: String) -> String {
        let lines = text.prefix(textLimit)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.joined(separator: lineSeparator)
    }
}

// MARK: - Formatting

public extension SubtitleDocument {

    /// `SubRip · 842 cues · 1:47:22`
    var summary: String {
        let cues = Human.count(entries.count, "cue")
        var fields = [format, isTruncated ? "showing the first \(cues)" : cues]
        if duration > 0 { fields.append(Human.timecode(duration)) }
        return Human.fields(fields)
    }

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
