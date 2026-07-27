//
//  PreviewViewController.swift
//  QLAllArchivePreview
//
//  Everything lives in QLAllKit; this shim only says which group it is.
//

import QLAllKit

final class PreviewViewController: PreviewHostController {
    override class var group: PreviewGroup { .archive }

    override func makeRenderer() -> any PreviewRenderer { ArchivePreviewRenderer() }
}
