// Usage (from the repo root):
//   swift scripts/make-ios-icon.swift
// Regenerates MarqueeiOS's AppIcon from the tvOS App Icon - Large image stack,
// so the iPhone, iPad, Mac and Apple TV icons share the same artwork.
import AppKit
// iOS masks the icon itself, so this is a full-bleed, opaque 1024×1024 square:
// the centered square of the composited back/middle/front layers.
let stack = "AListTV/Assets.xcassets/AppIcon.brandassets/App Icon - Large.imagestack"
let layers = ["Back/back", "Middle/middle", "Front/front"].map { name -> NSImage in
    let parts = name.split(separator: "/")
    return NSImage(contentsOfFile: "\(stack)/\(parts[0]).imagestacklayer/Content.imageset/\(parts[1]).png")!
}
let output = "MarqueeiOS/Assets.xcassets/AppIcon.appiconset/icon_1024.png"
let size: CGFloat = 1024
let crop = NSRect(x: 256, y: 0, width: 768, height: 768) // centered square of the 1280×768 stack

// An RGB context with no alpha channel: App Store icons must be opaque.
let context = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
context.interpolationQuality = .high
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
let rect = NSRect(x: 0, y: 0, width: size, height: size)
NSColor.black.setFill()
rect.fill()
for layer in layers {
    layer.draw(in: rect, from: crop, operation: .sourceOver, fraction: 1)
}
NSGraphicsContext.restoreGraphicsState()
let png = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
try! png.write(to: URL(fileURLWithPath: output))
print("ok")
