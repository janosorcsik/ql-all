import CoreSpotlight
import Foundation
import OSLog
import QLAllVideoKit

/// Spotlight importer for the container formats macOS cannot demux.
///
/// Unlike the Quick Look extensions in this project there is no shared host base
/// class: `CSImportExtension` already reduces to a single method, and there is
/// exactly one importer group, so a base class would add indirection for nothing.
final class VideoImportExtension: CSImportExtension {
    private let log = Logger(subsystem: "dev.local.qlall", category: "video.spotlight")

    override func update(
        _ attributes: CSSearchableItemAttributeSet,
        forFileAt contentURL: URL
    ) throws {
        do {
            try VideoSpotlightImporter.update(attributes, forFileAt: contentURL)
            log.info("indexed \(contentURL.lastPathComponent, privacy: .public)")
        } catch {
            // Throwing tells Spotlight to skip the item instead of storing a
            // half-filled record, so a broken file never poisons the index.
            log.error(
                "failed \(contentURL.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
            throw error
        }
    }
}
