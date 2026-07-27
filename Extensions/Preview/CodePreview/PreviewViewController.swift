//
//  PreviewViewController.swift
//  QLAllCodePreview
//
//  The whole extension. Everything else lives in QLAllKit.
//

import QLAllKit

final class PreviewViewController: PreviewHostController {
    override class var group: PreviewGroup { .code }
    override func makeRenderer() -> any PreviewRenderer { CodePreviewRenderer() }
}
