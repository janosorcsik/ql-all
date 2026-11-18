import Foundation
import QLAllKit

/// Everything we want to *display* about a video, flattened into a `Sendable` value.
///
/// Built from `VideoInfo` (the container header) plus the file size. Bitrate
/// prefers the container's declared figure and falls back to size ÷ duration —
/// the container bitrate either way, which is what media info panels show.
public struct VideoDocument: Sendable {

    public let url: URL
    public let width: Int
    public let height: Int
    public let frameRate: Double
    public let duration: Double
    public let containerName: String
    public let codecName: String
    public let fileSize: Int64

    public let isHDR: Bool
    public let isDolbyVision: Bool
    public let doviProfile: Int?
    public let transferFunctionName: String
    public let bitsPerComponent: Int

    public let audioCodecName: String?
    public let audioSampleRate: Int?
    public let audioChannels: Int?
    public let audioTracks: [VideoInfo.Track]
    public let subtitleTracks: [VideoInfo.Track]

    /// Container bitrate in bits per second, derived. `nil` when the duration is
    /// unknown or absurdly short, where the number would be meaningless.
    public var bitrate: Double? {
        if declaredBitRate > 0 { return Double(declaredBitRate) }
        guard duration > 0.5, fileSize > 0 else { return nil }
        return Double(fileSize) * 8.0 / duration
    }
    private let declaredBitRate: Int64

    /// Pixel aspect corrected display size — anamorphic DVD rips are stored
    /// 720x576 but must be shown at 1024x576.
    public let displayAspectRatio: Double

    public init(url: URL, info: VideoInfo, fileSize: Int64) {
        self.url = url
        self.width = info.width
        self.height = info.height
        self.frameRate = info.frameRate
        self.duration = info.duration
        self.containerName = info.containerName
        self.codecName = info.codecName
        self.fileSize = fileSize
        self.isHDR = info.isHDR
        self.isDolbyVision = info.isDolbyVision
        self.doviProfile = info.doviProfile
        self.transferFunctionName = info.transferFunctionName
        self.bitsPerComponent = info.bitsPerComponent
        self.audioCodecName = info.audioCodecName
        self.audioSampleRate = info.audioSampleRate
        self.audioChannels = info.audioChannels
        self.audioTracks = info.audioTracks
        self.subtitleTracks = info.subtitleTracks
        self.displayAspectRatio = info.displayAspectRatio
        self.declaredBitRate = info.bitRate
    }

    /// Reads the metadata; header only, no decoding. Throws if the file is not a
    /// container FFmpeg can open, which lets Quick Look fall through to whatever
    /// else claims the type.
    public static func metadata(for url: URL) throws -> (document: VideoDocument, file: MediaFile) {
        let file = try MediaFile(url: url)
        let size = Int64((try? TextFileReader.fileSize(of: url)) ?? 0)
        return (VideoDocument(url: url, info: file.info, fileSize: size), file)
    }
}

// MARK: - Display formatting

extension VideoDocument {

    /// `1:47:22` / `4:31` — the QuickTime convention: hours only when present,
    /// minutes never zero-padded at the front.
    public static func timecode(_ seconds: Double) -> String {
        guard let seconds = seconds.plausibleSeconds else { return "--:--" }
        let total = Int(seconds.rounded())
        let (h, m, s) = (total / 3600, (total % 3600) / 60, total % 60)
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%d:%02d", m, s)
    }

    /// `8.4 Mbps` / `812 kbps`.
    public static func bitrateLabel(_ bitsPerSecond: Double) -> String {
        if bitsPerSecond >= 1_000_000 {
            return String(format: "%.1f Mbps", bitsPerSecond / 1_000_000)
        }
        return String(format: "%.0f kbps", bitsPerSecond / 1_000)
    }

    /// `24 fps` / `23.976 fps` — fractional rates matter to anyone checking a rip,
    /// so they are not rounded away.
    public static func frameRateLabel(_ fps: Double) -> String {
        guard fps > 0, fps.isFinite else { return "" }
        let rounded = (fps * 1000).rounded() / 1000
        return rounded == rounded.rounded()
            ? String(format: "%.0f fps", rounded)
            : String(format: "%.3f fps", rounded)
    }

    /// `5.1` / `7.1` / `Stereo` / `Mono` — channel counts as people name them.
    public static func channelLabel(_ channels: Int) -> String {
        switch channels {
        case 1: "Mono"
        case 2: "Stereo"
        case 6: "5.1"
        case 7: "6.1"
        case 8: "7.1"
        default: "\(channels)ch"
        }
    }

    /// `HDR10` / `HLG` / `Dolby Vision P8` / `SDR`.
    public var dynamicRangeLabel: String {
        if isDolbyVision {
            return doviProfile.map { "Dolby Vision P\($0)" } ?? "Dolby Vision"
        }
        guard isHDR else { return "SDR" }
        switch transferFunctionName {
        case "HLG": return "HLG"
        case "PQ": return bitsPerComponent >= 10 ? "HDR10" : "PQ"
        default: return "HDR"
        }
    }

    /// Human-readable display name for an FFmpeg video codec name.
    public static func prettyVideoCodecName(_ name: String) -> String {
        switch name {
        case "h264":        return "H.264"
        case "hevc":        return "HEVC"
        case "vp8":         return "VP8"
        case "vp9":         return "VP9"
        case "av1":         return "AV1"
        case "mpeg4":       return "MPEG-4"
        case "mpeg2video":  return "MPEG-2"
        case "mpeg1video":  return "MPEG-1"
        case "wmv1", "wmv2", "wmv3": return "WMV"
        case "vc1":         return "VC-1"
        case "h263":        return "H.263"
        case "theora":      return "Theora"
        case "mjpeg":       return "MJPEG"
        case "rv10", "rv20", "rv30", "rv40": return "RealVideo"
        case "flv":         return "FLV"
        case "vp6", "vp6f", "vp6a": return "VP6"
        case "dvvideo":     return "DV"
        case "prores":      return "ProRes"
        case "huffyuv":     return "HuffYUV"
        case "ffv1":        return "FFV1"
        case "cinepak":     return "Cinepak"
        case "svq1":        return "SVQ1"
        case "svq3":        return "SVQ3"
        case "rawvideo":    return "Raw"
        default:            return name.uppercased()
        }
    }

    /// Human-readable display name for an FFmpeg audio codec name.
    public static func prettyAudioCodecName(_ name: String) -> String {
        switch name {
        case "aac":         return "AAC"
        case "mp3":         return "MP3"
        case "ac3":         return "AC-3"
        case "eac3":        return "E-AC-3"
        case "dts":         return "DTS"
        case "opus":        return "Opus"
        case "vorbis":      return "Vorbis"
        case "flac":        return "FLAC"
        case "alac":        return "ALAC"
        case "truehd":      return "TrueHD"
        case "mp2":         return "MP2"
        case "wmav1", "wmav2", "wmapro": return "WMA"
        case "pcm_s16le", "pcm_s24le", "pcm_s32le", "pcm_f32le": return "PCM"
        default:            return name.uppercased()
        }
    }

    /// The compact fields the info bar shows, in reading order. Empty entries are
    /// dropped so a bare file with no audio does not render a row of dashes.
    public var videoSummaryFields: [String] {
        var fields: [String] = []
        if width > 0, height > 0 { fields.append("\(width)×\(height)") }
        if !codecName.isEmpty { fields.append(Self.prettyVideoCodecName(codecName)) }
        let fps = Self.frameRateLabel(frameRate)
        if !fps.isEmpty { fields.append(fps) }
        if let bitrate { fields.append(Self.bitrateLabel(bitrate)) }
        if isHDR || isDolbyVision { fields.append(dynamicRangeLabel) }
        if duration > 0 { fields.append(Self.timecode(duration)) }
        return fields
    }

    /// The sound fields of a file whose one sound track fits beside the video
    /// fields. Empty when `trackSummary` lists the tracks instead.
    public var audioSummaryFields: [String] {
        guard trackSummary == nil else { return [] }
        var fields: [String] = []
        if let audioCodecName, !audioCodecName.isEmpty {
            let codec = Self.prettyAudioCodecName(audioCodecName)
            let language = Self.languageName(audioTracks.first?.language)
            fields.append(language.map { "\($0) \(codec)" } ?? codec)
        }
        if let audioChannels, audioChannels > 0 { fields.append(Self.channelLabel(audioChannels)) }
        if let audioSampleRate, audioSampleRate > 0 {
            fields.append(String(format: "%.3g kHz", Double(audioSampleRate) / 1000))
        }
        return fields
    }

    /// A second header line naming every sound and subtitle track:
    /// `Audio: Hungarian E-AC-3 7.1, English DTS 5.1  ·  Subtitles: Hungarian,
    /// English (forced)`. `nil` when there is one sound track and no subtitle.
    public var trackSummary: String? {
        Self.trackSummary(audio: audioTracks, subtitles: subtitleTracks)
    }

    static func trackSummary(audio audioTracks: [VideoInfo.Track],
                             subtitles subtitleTracks: [VideoInfo.Track]) -> String? {
        guard audioTracks.count > 1 || !subtitleTracks.isEmpty else { return nil }
        var groups: [String] = []
        let audio = listing(audioTracks.map(audioLabel), limit: listedAudioTracks)
        if !audio.isEmpty { groups.append("Audio: " + audio) }
        let subtitles = listing(subtitleTracks.map(subtitleLabel),
                                limit: listedSubtitleTracks)
        if !subtitles.isEmpty { groups.append("Subtitles: " + subtitles) }
        return Human.fields(groups)
    }

    /// A disc rip can carry dozens of tracks; the line names the first few
    /// kinds and counts the rest.
    static let listedAudioTracks = 4
    static let listedSubtitleTracks = 8

    /// `Hungarian E-AC-3 7.1`, `English AAC Stereo (commentary)`.
    static func audioLabel(_ track: VideoInfo.Track) -> String {
        var words: [String] = []
        if let language = languageName(track.language) { words.append(language) }
        if !track.codecName.isEmpty { words.append(prettyAudioCodecName(track.codecName)) }
        if track.channels > 0 { words.append(channelLabel(track.channels)) }
        if track.isCommentary { words.append("(commentary)") }
        return words.joined(separator: " ")
    }

    /// `English`, `English (forced)`, `English (SDH)`; the format's name when
    /// the track does not say what language it is in.
    static func subtitleLabel(_ track: VideoInfo.Track) -> String {
        var words = [languageName(track.language) ?? prettySubtitleCodecName(track.codecName)]
        if track.isForced { words.append("(forced)") }
        if track.isHearingImpaired { words.append("(SDH)") }
        if track.isCommentary { words.append("(commentary)") }
        return words.joined(separator: " ")
    }

    static func prettySubtitleCodecName(_ name: String) -> String {
        switch name {
        case "subrip", "srt":       return "SRT"
        case "ass", "ssa":          return "ASS"
        case "webvtt":              return "WebVTT"
        case "mov_text":            return "Text"
        case "hdmv_pgs_subtitle":   return "PGS"
        case "dvd_subtitle":        return "VobSub"
        case "dvb_subtitle":        return "DVB"
        case "dvb_teletext":        return "Teletext"
        case "eia_608", "eia_708":  return "Closed captions"
        default:                    return name.isEmpty ? "Unknown" : name.uppercased()
        }
    }

    /// `hun` → `Hungarian`. Containers store ISO 639 codes, two or three
    /// letters, sometimes with a region; the system knows their names. The
    /// codes that mean "no particular language" name nothing worth showing.
    static func languageName(_ code: String?) -> String? {
        guard let code = code?.trimmingCharacters(in: .whitespaces).lowercased(),
              (2...12).contains(code.count),
              !["und", "mul", "zxx", "mis", "qaa", "unk"].contains(code),
              code.unicodeScalars.allSatisfy({ ($0.isASCII && $0.properties.isAlphabetic) || $0 == "-" || $0 == "_" })
        else { return nil }
        if let name = english.localizedString(forIdentifier: code), !name.isEmpty, name.lowercased() != code {
            return name
        }
        return code.count <= 3 ? code.uppercased() : nil
    }

    private static let english = Locale(identifier: "en_US")

    /// Joins labels in their order, folding repeats into `English ×2` and
    /// everything past `limit` kinds into `+3 more`.
    static func listing(_ labels: [String], limit: Int) -> String {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for label in labels where !label.isEmpty {
            if counts[label] == nil { order.append(label) }
            counts[label, default: 0] += 1
        }
        var parts = order.prefix(limit).map { label in
            counts[label]! > 1 ? "\(label) ×\(counts[label]!)" : label
        }
        let rest = order.dropFirst(limit).reduce(0) { $0 + counts[$1]! }
        if rest > 0 { parts.append("+\(rest) more") }
        return parts.joined(separator: ", ")
    }
}
