import Foundation

/// One extension per group so each can be toggled in System Settings.
///
/// Transmission's competing torrent preview extension is disabled by
/// `make enable` / `install.sh` (`pluginkit -e ignore`) so ours wins.
public enum PreviewGroup: String, Sendable, CaseIterable {
    case nfo
    case video
    case subtitle
    case epub
    case markdown
    case code
    case archive
    case torrent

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

    /// As in "Couldn't read this torrent file."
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

    /// Explain failures in the panel instead of throwing, for types whose
    /// system fallback is only the generic icon.
    public var explainsFailures: Bool {
        switch self {
        case .torrent, .epub, .archive: return true
        case .nfo, .video, .subtitle, .markdown, .code: return false
        }
    }
}
