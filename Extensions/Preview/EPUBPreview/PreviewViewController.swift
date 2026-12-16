//
//  PreviewViewController.swift
//  QLAllEPUBPreview
//
//  The whole extension. Everything real lives in QLAllKit.
//

import Foundation
import QLAllKit

final class PreviewViewController: PreviewHostController {
    override class var group: PreviewGroup { .epub }
    override func makeRenderer() -> any PreviewRenderer { EPUBPreviewRenderer() }
    override func makeInspectorThumbnailRenderer(for url: URL) -> (any ThumbnailRenderer)? {
        // Finder icons for EPUB are Apple's; Get Info shows the cover from here.
        ["mobi", "azw", "azw3", "prc"].contains(url.pathExtension.lowercased())
            ? MOBIThumbnailRenderer() : EPUBCoverThumbnailRenderer()
    }
}
