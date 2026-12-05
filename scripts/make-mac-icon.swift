// Usage (from the repo root):
//   swift scripts/make-mac-icon.swift
// Regenerates MarqueeMac's AppIcon from the tvOS App Icon - Large image stack,
// so the Mac and Apple TV icons stay the same artwork.
import AppKit
// Builds the macOS app icon from the tvOS icon's layers: a square crop of the
// composited back/middle/front, clipped to the macOS icon body (824 pt on a
// 1024 canvas) with the standard drop shadow.
let stack = "AListTV/Assets.xcassets/AppIcon.brandassets/App Icon - Large.imagestack"
let layers = ["Back/back", "Middle/middle", "Front/front"].map { name -> NSImage in
    let parts = name.split(separator: "/")
    return NSImage(contentsOfFile: "\(stack)/\(parts[0]).imagestacklayer/Content.imageset/\(parts[1]).png")!
}
let outDir = "MarqueeMac/Assets.xcassets/AppIcon.appiconset"

let canvas: CGFloat = 1024, body: CGFloat = 824, inset = (canvas - body) / 2
let crop = NSRect(x: 256, y: 0, width: 768, height: 768) // centered square of the 1280×768 stack

func render(pixels: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: canvas, height: canvas)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    let rect = NSRect(x: inset, y: inset, width: body, height: body)
    let shape = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)
    // Shadow under the body.
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = 20
    shadow.shadowOffset = NSSize(width: 0, height: -12)
    shadow.set()
    NSColor.black.setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()
    // Artwork clipped to the body.
    NSGraphicsContext.saveGraphicsState()
    shape.addClip()
    for layer in layers {
        layer.draw(in: rect, from: crop, operation: .sourceOver, fraction: 1)
    }
    NSGraphicsContext.restoreGraphicsState()
    // Hairline edge, as macOS icons have.
    NSColor.white.withAlphaComponent(0.12).setStroke()
    let edge = NSBezierPath(roundedRect: rect.insetBy(dx: 1.5, dy: 1.5), xRadius: 183.5, yRadius: 183.5)
    edge.lineWidth = 3
    edge.stroke()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    let data = render(pixels: points * scale).representation(using: .png, properties: [:])!
    try! data.write(to: URL(fileURLWithPath: outDir + "/" + name))
}
print("ok")
