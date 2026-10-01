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
    public let audioTrackCount: Int
    public let subtitleTrackCount: Int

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
        self.audioTrackCount = info.audioTracks.count
        self.subtitleTrackCount = info.subtitleTracks.count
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

    public var audioSummaryFields: [String] {
        var fields: [String] = []
        if let audioCodecName, !audioCodecName.isEmpty {
            fields.append(Self.prettyAudioCodecName(audioCodecName))
        }
        if let audioChannels, audioChannels > 0 { fields.append(Self.channelLabel(audioChannels)) }
        if let audioSampleRate, audioSampleRate > 0 {
            fields.append(String(format: "%.3g kHz", Double(audioSampleRate) / 1000))
        }
        if audioTrackCount > 1 { fields.append(Human.count(audioTrackCount, "audio track")) }
        if subtitleTrackCount > 0 { fields.append(Human.count(subtitleTrackCount, "subtitle track")) }
        return fields
    }
}
