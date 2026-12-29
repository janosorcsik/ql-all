import Foundation

/// The eight independently disableable Quick Look groups.
///
/// Every group has a preview extension; NFO, Video and the MOBI side of
/// `epub` also have a thumbnail extension. Separate extensions let the user
/// toggle each one in System Settings.
///
/// Transmission ships a competing `org.bittorrent.torrent` preview extension
/// (`org.m0k.transmission.QuickLookExtension`). `make enable` (run by
/// `make install`) and `install.sh` disable it with `pluginkit -e ignore`, so
/// ours wins deterministically.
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
        case .epub:     return "Books (EPUB, MOBI)"
        case .markdown: return "Markdown"
        case .code:     return "Source Code"
        case .archive:  return "Archive"
        case .torrent:  return "Torrent"
        }
    }

    /// SF Symbol for the group, used in the host app.
    public var symbol: String {
        switch self {
        case .nfo:      return "text.page"
        case .video:    return "film"
        case .subtitle: return "captions.bubble"
        case .epub:     return "book"
        case .markdown: return "doc.richtext"
        case .code:     return "chevron.left.forwardslash.chevron.right"
        case .archive:  return "archivebox"
        case .torrent:  return "arrow.down.circle"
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
