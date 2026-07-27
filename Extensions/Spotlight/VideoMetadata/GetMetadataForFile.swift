import CoreServices
import Foundation
import OSLog
import QLAllVideoKit

/// The legacy Spotlight importer entry point, called by `mdworker`.
///
/// `main.c` wires this symbol into the `ImporterImportData` slot of the
/// `MDImporterInterfaceStruct` vtable. CoreServices resolves it by name, so the
/// `@_cdecl` label must stay exactly `GetMetadataForFile`.
///
/// Returning `false` tells Spotlight we could not read the file; it then stores
/// nothing rather than a half-filled record, and other importers get a chance.
///
/// Everything here runs inside `mdworker`, a short-lived sandboxed process that
/// Spotlight will kill if we take too long — hence header-only demux, no
/// decoding, no seeking.
@_cdecl("GetMetadataForFile")
public func GetMetadataForFile(
    _ thisInterface: UnsafeMutableRawPointer?,
    _ attributes: CFMutableDictionary?,
    _ contentTypeUTI: CFString?,
    _ pathToFile: CFString?
) -> DarwinBoolean {
    let log = Logger(subsystem: "dev.local.qlall", category: "video.mdimporter")

    guard let attributes, let pathToFile else {
        log.error("missing attributes dictionary or path")
        return false
    }

    let path = pathToFile as String
    let url = URL(fileURLWithPath: path)
    let name = url.lastPathComponent

    do {
        let values = try VideoSpotlightImporter.attributes(forFileAt: url)

        // CFMutableDictionary bridges to NSMutableDictionary, which spares us
        // CFDictionarySetValue plus manual CFNumber boxing for every key.
        let sink = attributes as NSMutableDictionary

        // The one attribute the user asked for: Finder's "Show item info" line
        // reads `kMDItemDurationSeconds` and formats it itself.
        if let duration = values.duration {
            sink[kMDItemDurationSeconds as String] = duration
        }

        if let width = values.pixelWidth, let height = values.pixelHeight {
            sink[kMDItemPixelWidth as String] = width
            sink[kMDItemPixelHeight as String] = height
            sink[kMDItemPixelCount as String] = width * height
        }

        if let bits = values.bitsPerSample {
            sink[kMDItemBitsPerSample as String] = bits
        }

        if let bitrate = values.totalBitRate {
            sink[kMDItemTotalBitRate as String] = bitrate
        }

        if !values.codecs.isEmpty {
            sink[kMDItemCodecs as String] = values.codecs
        }

        if !values.mediaTypes.isEmpty {
            sink[kMDItemMediaTypes as String] = values.mediaTypes
        }

        if let sampleRate = values.audioSampleRate {
            sink[kMDItemAudioSampleRate as String] = sampleRate
        }

        if let channels = values.audioChannelCount {
            sink[kMDItemAudioChannelCount as String] = channels
        }

        if !values.languages.isEmpty {
            sink[kMDItemLanguages as String] = values.languages
        }

        log.info("indexed \(name, privacy: .public) (\(values.duration ?? 0, privacy: .public)s)")
        return true
    } catch {
        log.error("failed \(name, privacy: .public): \(error.localizedDescription, privacy: .public)")
        return false
    }
}
