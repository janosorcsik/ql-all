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

    /// What to call one file of this kind in a sentence: "Couldn't read this
    /// torrent file."
    public var fileNoun: String {
        switch self {
        case .nfo:      return "NFO file"
        case .video:    return "video"
        case .subtitle: return "subtitle file"
        case .epub:     return "book"
        case .markdown: return "document"
        case .code:     return "file"
        case .archive:  return "archive"
        case .torrent:  return "torrent file"
        }
    }

    /// Whether a failed parse should be *explained* in the panel rather than
    /// thrown back to Quick Look.
    ///
    /// Throwing lets the system try its next generator, which is the right
    /// call when that generator is useful: a malformed `.srt` or `.md` still
    /// reads fine as plain text, an `.mp4` we cannot decode may still play.
    /// For the types here the fallback is the generic document icon, and a
    /// sentence saying what went wrong is more use than that.
    public var explainsFailures: Bool {
        switch self {
        case .torrent, .epub, .archive: return true
        case .nfo, .video, .subtitle, .markdown, .code: return false
        }
    }
}
