import AppKit

// Args: <app_icon_src> <menubar_eagle_src> <iconset_dir> <menubar_out_png>
let appSrcPath = CommandLine.arguments[1]
let barSrcPath = CommandLine.arguments[2]
let iconsetDir = CommandLine.arguments[3]
let barOutPath = CommandLine.arguments[4]

guard let appSrc = NSImage(contentsOfFile: appSrcPath) else {
    fputs("Failed to load app icon source\n", stderr)
    exit(1)
}
guard let barSrc = NSImage(contentsOfFile: barSrcPath),
      let barCG = barSrc.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("Failed to load menubar icon source\n", stderr)
    exit(1)
}

// 1. Render macOS squircle AppIcon PNGs (16..1024px)
func renderAppIcon(px: Int) -> Data? {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    let s = CGFloat(px)
    let inset = s * 0.08
    let card = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = card.width * 0.225
    let path = NSBezierPath(roundedRect: card, xRadius: radius, yRadius: radius)
    path.addClip()
    appSrc.draw(in: card, from: .zero, operation: .sourceOver, fraction: 1.0)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let iconNames: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)
]
for (name, px) in iconNames {
    if let data = renderAppIcon(px: px) {
        try? data.write(to: URL(fileURLWithPath: "\(iconsetDir)/\(name)"))
    }
}

// 2. Convert black-on-white silhouette into crisp 40x40 (@2x for 20x20pt) alpha-masked monochrome template PNG
let targetPx = 40
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: targetPx, pixelsHigh: targetPx,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .calibratedRGB, bytesPerRow: targetPx * 4, bitsPerPixel: 32
)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSGraphicsContext.current?.imageInterpolation = .high
// Fill with pure white first so margins never become opaque black
NSColor.white.setFill()
NSRect(x: 0, y: 0, width: targetPx, height: targetPx).fill()
let srcW = barSrc.size.width
let srcH = barSrc.size.height
let cropInsetX = srcW * 0.14
let cropInsetY = srcH * 0.14
let srcRect = NSRect(x: cropInsetX, y: cropInsetY, width: srcW - cropInsetX * 2, height: srcH - cropInsetY * 2)
barSrc.draw(in: NSRect(x: 2, y: 2, width: targetPx - 4, height: targetPx - 4), from: srcRect, operation: .sourceOver, fraction: 1.0)
NSGraphicsContext.restoreGraphicsState()

// Directly write pure black + alpha into raw RGBA buffer (immune to NSColor colorspace bugs)
if let ptr = rep.bitmapData {
    let bpr = rep.bytesPerRow
    for y in 0..<targetPx {
        for x in 0..<targetPx {
            let off = y * bpr + x * 4
            let r = Double(ptr[off]) / 255.0
            let g = Double(ptr[off + 1]) / 255.0
            let b = Double(ptr[off + 2]) / 255.0
            let lum = 0.299 * r + 0.587 * g + 0.114 * b
            var alpha = max(0.0, min(1.0, (0.85 - lum) / 0.65))
            if alpha < 0.08 { alpha = 0.0 }
            ptr[off] = 0
            ptr[off + 1] = 0
            ptr[off + 2] = 0
            ptr[off + 3] = UInt8(round(alpha * 255.0))
        }
    }
}
if let png = rep.representation(using: .png, properties: [:]) {
    try? png.write(to: URL(fileURLWithPath: barOutPath))
}
