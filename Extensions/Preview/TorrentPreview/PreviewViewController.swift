//
//  PreviewViewController.swift
//  QLAllTorrentPreview
//
//  Everything lives in QLAllKit; this shim only says which group it is.
//

import QLAllKit

final class PreviewViewController: PreviewHostController {
    override class var group: PreviewGroup { .torrent }

    override func makeRenderer() -> any PreviewRenderer { TorrentPreviewRenderer() }
}
