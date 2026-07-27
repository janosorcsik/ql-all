import Foundation
import QLAllKit
import VidCore

/// Everything we want to *display* about a video, flattened into a `Sendable` value.
///
/// `VidCore.VideoInfo` is the raw source, but it is not `Sendable` and it is missing
/// the one number a media nerd looks for first: bitrate. FFmpeg exposes
/// `AVFormatContext.bit_rate`, but VidCore's bridge does not surface it, so we derive
/// it from file size and duration. That is the container bitrate (video + audio +
/// overhead), which is what every media info panel shows anyway.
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
        guard duration > 0.5, fileSize > 0 else { return nil }
        return Double(fileSize) * 8.0 / duration
    }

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
    }

    /// Reads the metadata without starting playback.
    ///
    /// `MediaDecoder.init` demuxes the header only, so this is cheap enough for the
    /// thumbnail path too. Throws if the file is not decodable, which lets Quick Look
    /// fall through to whatever else claims the type.
    public static func metadata(for url: URL) throws -> (document: VideoDocument, decoder: MediaDecoder) {
        let decoder = try MediaDecoder(url: url)
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let document = VideoDocument(url: url, info: decoder.videoInfo, fileSize: size)
        return (document, decoder)
    }

    /// Natural size for the preview window, clamped to 1080p.
    ///
    /// Quick Look will happily hand a 4K clip a 3840pt-wide window that runs off
    /// the screen; VidPreview clamps the same way.
    public var preferredPreviewSize: CGSize {
        guard width > 0, height > 0 else { return CGSize(width: 960, height: 540) }
        let aspect = displayAspectRatio > 0 ? displayAspectRatio : Double(width) / Double(height)
        var w = Double(width) * (aspect / (Double(width) / Double(height)))
        var h = Double(height)
        let maxW = 1920.0, maxH = 1080.0
        if w > maxW { h *= maxW / w; w = maxW }
        if h > maxH { w *= maxH / h; h = maxH }
        return CGSize(width: w.rounded(), height: h.rounded())
    }
}

// MARK: - Display formatting

extension VideoDocument {

    /// `1:47:22` / `4:31` — the QuickTime convention: hours only when present,
    /// minutes never zero-padded at the front.
    public static func timecode(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--:--" }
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

    /// The compact fields the info bar shows, in reading order. Empty entries are
    /// dropped so a bare file with no audio does not render a row of dashes.
    public var videoSummaryFields: [String] {
        var fields: [String] = []
        if width > 0, height > 0 { fields.append("\(width)×\(height)") }
        if !codecName.isEmpty { fields.append(codecName.uppercased()) }
        let fps = Self.frameRateLabel(frameRate)
        if !fps.isEmpty { fields.append(fps) }
        if let bitrate { fields.append(Self.bitrateLabel(bitrate)) }
        if isHDR || isDolbyVision { fields.append(dynamicRangeLabel) }
        if duration > 0 { fields.append(Self.timecode(duration)) }
        return fields
    }

    public var audioSummaryFields: [String] {
        var fields: [String] = []
        if let audioCodecName, !audioCodecName.isEmpty { fields.append(audioCodecName.uppercased()) }
        if let audioChannels, audioChannels > 0 { fields.append(Self.channelLabel(audioChannels)) }
        if let audioSampleRate, audioSampleRate > 0 {
            fields.append(String(format: "%.3g kHz", Double(audioSampleRate) / 1000))
        }
        if audioTrackCount > 1 { fields.append("\(audioTrackCount) audio") }
        if subtitleTrackCount > 0 { fields.append("\(subtitleTrackCount) subtitle") }
        return fields
    }
}
