import CoreSpotlight
import Foundation
import QLAllKit
import VidCore

/// Fills in Spotlight metadata for the container formats macOS cannot demux.
///
/// This is what makes Finder's *Show View Options → Show item info* line appear
/// under the icon (`00:03:24` for a movie, `1920 × 1080` for an image). That line
/// is **not** a Quick Look feature: Finder reads it from the Spotlight index, so
/// the only way to populate it is a Spotlight importer.
///
/// Why this can work at all, unlike the thumbnail fight documented in
/// `docs/99-KNOWN-ISSUES.md`: Apple's `/System/Library/Spotlight/CoreMedia.mdimporter`
/// claims only concrete types (`public.mpeg-4`, `com.apple.quicktime-movie`,
/// `public.3gpp`, `public.mpeg`, …) and deliberately **not** the `public.movie`
/// umbrella. Our own `dev.local.qlall.video.*` identifiers therefore have no
/// competitor on the import point — no `.secure` extension point, no legacy
/// generator, nothing to lose a priority race against.
///
/// We reuse the same VidCore header-only demux the thumbnailer uses, so the cost
/// is one `MediaDecoder` construction per file: no decoding, no seeking.
///
/// ## Two delivery paths
///
/// The extracted values are consumed twice, because macOS has two unrelated
/// Spotlight plug-in mechanisms and only one of them reaches `mdls`:
///
/// - ``attributes(forFileAt:)`` → ``Attributes/apply(to:)-legacy`` feeds the
///   **legacy CFPlugIn `.mdimporter`** that `mdworker` loads. This is the path
///   that actually populates `kMDItemDurationSeconds` and therefore Finder's
///   item-info line.
/// - ``update(_:forFileAt:)`` feeds a modern `CSImportExtension`, which writes
///   into the CoreSpotlight *search* index. Harmless to ship, but it does not
///   show up in `mdls` or Get Info.
public enum VideoSpotlightImporter {

    /// Everything we can learn from a media header, in Spotlight's own units.
    ///
    /// Deliberately plain and `Sendable`: it is produced once and then written
    /// out through two very different APIs (`CSSearchableItemAttributeSet`
    /// properties and raw `CFMutableDictionary` keys).
    public struct Attributes: Sendable {
        public var duration: Double?
        public var pixelWidth: Int?
        public var pixelHeight: Int?
        public var bitsPerSample: Int?
        /// Container bitrate in **kbps**, which is the unit Spotlight stores.
        public var totalBitRate: Int?
        public var codecs: [String]
        public var mediaTypes: [String]
        public var audioSampleRate: Int?
        public var audioChannelCount: Int?
        public var languages: [String]
    }

    /// Reads the media header of `url` and returns Spotlight-ready values.
    ///
    /// Throws when the file cannot be demuxed, which tells Spotlight to leave the
    /// item alone rather than indexing a half-filled record.
    public static func attributes(forFileAt url: URL) throws -> Attributes {
        try TransportStreamGuard.check(url)

        let (document, decoder) = try VideoDocument.metadata(for: url)
        defer { decoder.close() }
        let info = decoder.videoInfo

        guard document.duration > 0 || document.width > 0 else {
            throw QLAllError.malformed("no usable media header")
        }

        var result = Attributes(codecs: [], mediaTypes: [], languages: [])

        // The single attribute the user actually asked for. Finder's item info
        // line formats this itself, so we hand over raw seconds.
        if document.duration > 0 {
            result.duration = document.duration
        }

        if document.width > 0, document.height > 0 {
            result.pixelWidth = document.width
            result.pixelHeight = document.height
        }

        if document.bitsPerComponent > 0 {
            result.bitsPerSample = document.bitsPerComponent
        }

        // `bitrate` is derived from file size (VidCore does not surface
        // AVFormatContext.bit_rate) so it is a container-level figure — which is
        // exactly what `kMDItemTotalBitRate` means.
        if let bitrate = document.bitrate, bitrate.isFinite, bitrate > 0 {
            result.totalBitRate = Int(bitrate / 1000)
        }

        result.codecs = codecs(for: document)
        result.mediaTypes = mediaTypes(for: document)

        if let sampleRate = document.audioSampleRate, sampleRate > 0 {
            result.audioSampleRate = sampleRate
        }
        if let channels = document.audioChannels, channels > 0 {
            result.audioChannelCount = channels
        }

        result.languages = languages(for: info)
        return result
    }

    /// Populates a modern `CSSearchableItemAttributeSet` from the media header.
    ///
    /// Kept for the `CSImportExtension` target. See the note on the two delivery
    /// paths above: this does *not* affect `mdls` or Finder's item-info line.
    public static func update(
        _ attributes: CSSearchableItemAttributeSet,
        forFileAt url: URL
    ) throws {
        let values = try self.attributes(forFileAt: url)

        if let duration = values.duration {
            attributes.duration = NSNumber(value: duration)
        }
        if let width = values.pixelWidth, let height = values.pixelHeight {
            attributes.pixelWidth = NSNumber(value: width)
            attributes.pixelHeight = NSNumber(value: height)
            attributes.pixelCount = NSNumber(value: width * height)
        }
        if let bits = values.bitsPerSample {
            attributes.bitsPerSample = NSNumber(value: bits)
        }
        if let bitrate = values.totalBitRate {
            attributes.totalBitRate = NSNumber(value: bitrate)
        }
        if !values.codecs.isEmpty { attributes.codecs = values.codecs }
        if !values.mediaTypes.isEmpty { attributes.mediaTypes = values.mediaTypes }
        if let sampleRate = values.audioSampleRate {
            attributes.audioSampleRate = NSNumber(value: sampleRate)
        }
        if let channels = values.audioChannelCount {
            attributes.audioChannelCount = NSNumber(value: channels)
        }
        if !values.languages.isEmpty { attributes.languages = values.languages }
    }

    /// Video codec first, then audio — matching how `CoreMedia.mdimporter` orders
    /// `kMDItemCodecs`, so Get Info panels read consistently across formats.
    private static func codecs(for document: VideoDocument) -> [String] {
        var result: [String] = []
        if !document.codecName.isEmpty {
            result.append(document.codecName.uppercased())
        }
        if let audio = document.audioCodecName, !audio.isEmpty {
            result.append(audio.uppercased())
        }
        return result
    }

    /// Spotlight expects the human-facing track-kind names Apple uses
    /// ("Video", "Sound", "Text"), not UTIs or codec names.
    private static func mediaTypes(for document: VideoDocument) -> [String] {
        var result: [String] = []
        if document.width > 0, document.height > 0 { result.append("Video") }
        if document.audioCodecName != nil { result.append("Sound") }
        if document.subtitleTrackCount > 0 { result.append("Text") }
        return result
    }

    /// Distinct audio + subtitle track languages. Scene releases routinely carry
    /// several dubs, and this is what makes `kind:movie language:hu` queries work.
    private static func languages(for info: VideoInfo) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for language in info.audioTracks.compactMap(\.language)
            + info.subtitleTracks.compactMap(\.language) {
            let tag = language.trimmingCharacters(in: .whitespaces).lowercased()
            guard !tag.isEmpty, tag != "und", seen.insert(tag).inserted else { continue }
            result.append(tag)
        }
        return result
    }
}
