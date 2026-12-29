import AppKit
import QuickLookUI

/// A torrent's files laid out the way Finder shows a folder. The facts
/// people copy (hash, magnet link) and where it came from sit in a footer.
@MainActor
public final class TorrentPreviewRenderer: PreviewRenderer {
    public init() {}

    public func prepare(url: URL) async throws -> PreviewContent {
        let document = try await parseOffMain { try TorrentDocument(url: url) }
        let metadata = document.metadata
        let view = FileTreeView(roots: document.roots, columns: [
            .init("Size", width: 88) { Human.bytes($0.totalSize) },
            .init("Pieces", width: 72) { $0.isDirectory ? "" : Human.integer($0.pieceCount) },
        ], background: Theme.editor.background)

        let header = MaterialBar()
        if !metadata.name.isEmpty { header.addTitle(metadata.name) }
        header.addSummary(document.summary)
        header.addSymbol(PreviewGroup.torrent.symbol)
        header.install(over: view.scrollView, in: view)

        let footer = MaterialBar(edge: .bottom)
        footer.addDetail("Info hash: \(metadata.infoHash)", monospaced: true, selectable: true)
        footer.addDetail(document.magnetLink, monospaced: true, selectable: true,
                         truncation: .byTruncatingMiddle)
        let provenance = Human.fields([Self.trackers(metadata.trackers), Self.provenance(metadata)])
        if !provenance.isEmpty { footer.addDetail(provenance) }
        if let comment = metadata.comment, !comment.isEmpty {
            footer.addDetail("\u{201c}\(comment)\u{201d}")
        }
        footer.install(over: view.scrollView, in: view)

        return PreviewContent(view: view, preferredSize: PreviewContent.documentSize)
    }

    private static func trackers(_ trackers: [String]) -> String {
        guard let first = trackers.first else { return "" }
        guard trackers.count > 1 else { return "Tracker: \(first)" }
        return "\(Human.count(trackers.count, "tracker")): \(first) and \(Human.integer(trackers.count - 1)) more"
    }

    private static func provenance(_ metadata: TorrentMetadata) -> String {
        let creator = metadata.createdBy.flatMap { $0.isEmpty ? nil : $0 }
        let date = metadata.creationDate.map(Human.date)
        switch (creator, date) {
        case let (creator?, date?): return "Created with \(creator) on \(date)"
        case let (creator?, nil): return "Created with \(creator)"
        case let (nil, date?): return "Created on \(date)"
        case (nil, nil): return ""
        }
    }
}
