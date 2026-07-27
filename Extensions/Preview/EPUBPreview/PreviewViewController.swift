//
//  PreviewViewController.swift
//  QLAllEPUBPreview
//
//  The whole extension. Everything real lives in QLAllKit.
//

import QLAllKit

final class PreviewViewController: PreviewHostController {
    override class var group: PreviewGroup { .epub }
    override func makeRenderer() -> any PreviewRenderer { EPUBPreviewRenderer() }
}
