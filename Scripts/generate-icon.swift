#!/usr/bin/env swift
//
// generate-icon.swift
//
// Draws QLAll's app icon programmatically and exports every size macOS
// expects into App/Assets.xcassets/AppIcon.appiconset, plus the Contents.json
// manifest. Reproducible from source — no binary is hand-committed; re-run
// this any time the design changes (`make icon`).
//
// Design: a rounded-square "document" tile (matching macOS 11+ icon
// conventions — content inset from the square, soft corner radius) in the
// same dark editor background QLAll's own Code/Archive/Subtitle previews
// use (Theme.editor, #1E1E1E), with a big magnifying-glass "quick look" glyph
// over a folded-corner document, in the app's own accent blue (#4FC1FF).

import AppKit
import CoreGraphics

// Fixed dark-editor colours. Theme.editor now follows the system appearance,
// but an app icon has to pick one look.
let backgroundHex = (0x1E, 0x1E, 0x1E)
let accentHex = (0x4F, 0xC1, 0xFF)
let foregroundHex = (0xD4, 0xD4, 0xD4)

func color(_ rgb: (Int, Int, Int), alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat(rgb.0) / 255, green: CGFloat(rgb.1) / 255, blue: CGFloat(rgb.2) / 255, alpha: alpha)
}

/// Draws the full icon into a context of the given pixel size (always square).
func draw(in context: CGContext, size: CGFloat) {
    context.saveGState()

    // Background: rounded square, macOS Big Sur+ icon convention keeps ~10%
    // margin around the visual "squircle" and uses a corner radius of ~22.5%
    // of the canvas.
    let inset = size * 0.05
    let rect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let radius = rect.width * 0.225
    let bgPath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    context.addPath(bgPath)
    context.setFillColor(color(backgroundHex))
    context.fillPath()

    // Subtle top-to-bottom gradient for depth (very slight, avoids a flat
    // sticker look without being gimmicky).
    context.saveGState()
    context.addPath(bgPath)
    context.clip()
    let gradientColors = [color(backgroundHex, alpha: 1), color((0x14, 0x14, 0x14), alpha: 1)] as CFArray
    if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: gradientColors, locations: [0, 1]) {
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: size), end: CGPoint(x: 0, y: 0), options: [])
    }
    context.restoreGState()

    // Folded-corner "document" card, centered, slightly left-of-center so
    // the magnifying glass can overlap its bottom-right corner.
    let cardWidth = size * 0.46
    let cardHeight = size * 0.58
    let cardFold = cardWidth * 0.28
    let cardX = size * 0.28
    let cardY = size * 0.24

    let cardPath = CGMutablePath()
    cardPath.move(to: CGPoint(x: cardX, y: cardY))
    cardPath.addLine(to: CGPoint(x: cardX, y: cardY + cardHeight))
    cardPath.addLine(to: CGPoint(x: cardX + cardWidth - cardFold, y: cardY + cardHeight))
    cardPath.addLine(to: CGPoint(x: cardX + cardWidth, y: cardY + cardHeight - cardFold))
    cardPath.addLine(to: CGPoint(x: cardX + cardWidth, y: cardY))
    cardPath.closeSubpath()

    context.addPath(cardPath)
    context.setFillColor(color(foregroundHex, alpha: 0.95))
    context.fillPath()

    // Folded-corner triangle, a touch darker than the card itself.
    let foldPath = CGMutablePath()
    foldPath.move(to: CGPoint(x: cardX + cardWidth - cardFold, y: cardY + cardHeight))
    foldPath.addLine(to: CGPoint(x: cardX + cardWidth - cardFold, y: cardY + cardHeight - cardFold))
    foldPath.addLine(to: CGPoint(x: cardX + cardWidth, y: cardY + cardHeight - cardFold))
    foldPath.closeSubpath()
    context.addPath(foldPath)
    context.setFillColor(color(backgroundHex))
    context.fillPath()

    // A few text lines on the card to read as "document", not just a blank
    // card — simple rounded rects in the background colour at low alpha.
    let lineInset = cardWidth * 0.16
    let lineHeight = size * 0.028
    let lineGap = size * 0.075
    var lineY = cardY + cardHeight - cardFold - lineGap * 1.4
    let lineWidths: [CGFloat] = [0.62, 0.74, 0.46, 0.68]
    for widthFraction in lineWidths {
        let lineRect = CGRect(
            x: cardX + lineInset,
            y: lineY,
            width: (cardWidth - lineInset * 2) * widthFraction,
            height: lineHeight
        )
        let linePath = CGPath(roundedRect: lineRect, cornerWidth: lineHeight / 2, cornerHeight: lineHeight / 2, transform: nil)
        context.addPath(linePath)
        context.setFillColor(color(backgroundHex, alpha: 0.55))
        context.fillPath()
        lineY -= lineGap
        if lineY < cardY + lineGap { break }
    }

    // Magnifying glass — the "Quick Look" glyph — overlapping the card's
    // bottom-right corner, in the accent blue.
    let glassCenter = CGPoint(x: size * 0.66, y: size * 0.34)
    let glassRadius = size * 0.155
    let glassLineWidth = size * 0.052

    // Soft shadow/halo behind the glass so it reads clearly against the card.
    context.saveGState()
    context.setShadow(offset: .zero, blur: size * 0.03, color: color(backgroundHex, alpha: 0.9))
    context.setStrokeColor(color(accentHex))
    context.setLineWidth(glassLineWidth)
    context.setLineCap(.round)
    context.addArc(center: glassCenter, radius: glassRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    context.strokePath()
    context.restoreGState()

    // Handle
    let handleStart = CGPoint(
        x: glassCenter.x + glassRadius * cos(.pi * 0.25) * 1.05,
        y: glassCenter.y - glassRadius * sin(.pi * 0.25) * 1.05
    )
    let handleEnd = CGPoint(
        x: handleStart.x + glassRadius * 0.85 * cos(.pi * 0.25),
        y: handleStart.y - glassRadius * 0.85 * sin(.pi * 0.25)
    )
    context.setStrokeColor(color(accentHex))
    context.setLineWidth(glassLineWidth * 1.05)
    context.setLineCap(.round)
    context.move(to: handleStart)
    context.addLine(to: handleEnd)
    context.strokePath()

    context.restoreGState()
}

func renderPNG(size pixelSize: Int) -> Data {
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let context = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fatalError("could not create CGContext for size \(pixelSize)")
    }
    draw(in: context, size: CGFloat(pixelSize))
    guard let cgImage = context.makeImage() else {
        fatalError("could not create CGImage for size \(pixelSize)")
    }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    guard let png = rep.representation(using: .png, properties: [:]) else {
        fatalError("could not encode PNG for size \(pixelSize)")
    }
    return png
}

// macOS 11+ AppIcon.appiconset: 10 raster sizes (1x/2x for 16/32/128/256/512).
struct IconSpec {
    let size: Int      // point size
    let scale: Int      // 1 or 2
    var filename: String { "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png" }
    var pixelSize: Int { size * scale }
}

let specs: [IconSpec] = [
    IconSpec(size: 16, scale: 1), IconSpec(size: 16, scale: 2),
    IconSpec(size: 32, scale: 1), IconSpec(size: 32, scale: 2),
    IconSpec(size: 128, scale: 1), IconSpec(size: 128, scale: 2),
    IconSpec(size: 256, scale: 1), IconSpec(size: 256, scale: 2),
    IconSpec(size: 512, scale: 1), IconSpec(size: 512, scale: 2),
]

let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
let scriptsDir = scriptURL.deletingLastPathComponent()
let projectRoot = scriptsDir.deletingLastPathComponent()
let appIconSet = projectRoot
    .appendingPathComponent("App")
    .appendingPathComponent("Assets.xcassets")
    .appendingPathComponent("AppIcon.appiconset")

try? FileManager.default.createDirectory(at: appIconSet, withIntermediateDirectories: true)

for spec in specs {
    let png = renderPNG(size: spec.pixelSize)
    let url = appIconSet.appendingPathComponent(spec.filename)
    try png.write(to: url)
    print("wrote \(spec.filename) (\(spec.pixelSize)x\(spec.pixelSize))")
}

// Contents.json manifest.
struct ContentsImage: Encodable {
    let filename: String
    let idiom: String
    let scale: String
    let size: String
}
struct ContentsInfo: Encodable {
    let author: String
    let version: Int
}
struct Contents: Encodable {
    let images: [ContentsImage]
    let info: ContentsInfo
}

let images = specs.map {
    ContentsImage(filename: $0.filename, idiom: "mac", scale: "\($0.scale)x", size: "\($0.size)x\($0.size)")
}
let contents = Contents(images: images, info: ContentsInfo(author: "xcode", version: 1))

let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
let contentsData = try encoder.encode(contents)
try contentsData.write(to: appIconSet.appendingPathComponent("Contents.json"))
print("wrote Contents.json")
print("done: \(appIconSet.path)")
