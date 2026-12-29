import AppKit
import QuickLookUI

/// An archive listing laid out the way Finder shows a folder.
@MainActor
public final class ArchivePreviewRenderer: PreviewRenderer {
    public init() {}

    public func prepare(url: URL) async throws -> PreviewContent {
        let document = try await parseOffMain { try ArchiveDocument(url: url) }
        let view = FileTreeView(roots: document.roots, columns: [
            .init("Size", width: 88) { Human.bytes($0.totalSize) },
            .init("Permissions", width: 104, monospaced: true) { ArchiveDocument.permissions($0.mode) },
            .init("Modified", width: 160, numeric: false) { $0.modified.map(Human.date) ?? "" },
        ], background: Theme.editor.background)
        let bar = MaterialBar.header(document.summary)
        bar.addSymbol(PreviewGroup.archive.symbol)
        bar.install(over: view.scrollView, in: view)
        return PreviewContent(view: view, preferredSize: PreviewContent.documentSize)
    }
}
