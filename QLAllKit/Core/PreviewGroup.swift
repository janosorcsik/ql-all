import Foundation

/// The eight independently installable / disableable Quick Look groups.
///
/// Each group ships **two** app extensions (one `com.apple.quicklook.preview`,
/// one `com.apple.quicklook.thumbnail`) so that the user can toggle them one by
/// one in System Settings, and so that macOS' UTI-specificity resolution can
/// pick the right renderer. See docs/06-ARCHITECTURE-PLAN.md §2.
///
/// `torrent` has its own dedicated preview extension (no thumbnail extension).
/// Transmission ships a competing `org.bittorrent.torrent` preview extension
/// (`org.m0k.transmission.QuickLookExtension`), but per docs/08-CONTINUATION-PLAN.md
/// §9.8 it is disabled via `pluginkit -e ignore` during `make install` so our own
/// extension — with a directory tree, magnet link, tracker list and full
/// metadata header — wins deterministically instead.
public enum PreviewGroup: String, Sendable, CaseIterable {
    case nfo
    case video
    case subtitle
    case epub
    case markdown
    case code
    case archive
    case torrent

    /// Human readable name, used in the host app UI and in log messages.
    public var displayName: String {
        switch self {
        case .nfo:      return "NFO"
        case .video:    return "Video"
        case .subtitle: return "Subtitles"
        case .epub:     return "EPUB"
        case .markdown: return "Markdown"
        case .code:     return "Source Code"
        case .archive:  return "Archive"
        case .torrent:  return "Torrent"
        }
    }

    /// Bundle identifier of this group's preview extension.
    public var previewBundleID: String { "dev.local.qlall.\(rawValue).preview" }

    /// Bundle identifier of this group's thumbnail extension.
    public var thumbnailBundleID: String { "dev.local.qlall.\(rawValue).thumbnail" }

    /// `true` when the group is implemented. Used by the host app to report progress.
    public var isImplemented: Bool {
        switch self {
        case .nfo, .video, .subtitle, .epub, .markdown, .code, .archive, .torrent: return true
        default:                      return false
        }
    }
}
