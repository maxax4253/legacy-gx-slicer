// Draws Legacy GX Slicer's app icon (original artwork): printed layers stacking up under a nozzle,
// on a teal tile. Run: swift scripts/make_icon.swift OUT_DIR  → OUT_DIR/AppIcon.iconset/*.png
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "build")
let set = out.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let u = s / 1024   // design units

    // Tile: macOS icon grid leaves a margin; 824 × 824 rounded square centred.
    let tile = NSRect(x: 100 * u, y: 100 * u, width: 824 * u, height: 824 * u)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185 * u, yRadius: 185 * u)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
    shadow.shadowBlurRadius = 18 * u
    shadow.shadowOffset = NSSize(width: 0, height: -8 * u)
    shadow.set()
    NSColor(srgbRed: 0.05, green: 0.45, blue: 0.42, alpha: 1).setFill()
    tilePath.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [NSColor(srgbRed: 0.16, green: 0.78, blue: 0.70, alpha: 1),
                        NSColor(srgbRed: 0.04, green: 0.46, blue: 0.47, alpha: 1)])!
        .draw(in: tilePath, angle: -90)

    // Build plate.
    NSColor.white.withAlphaComponent(0.28).setFill()
    NSBezierPath(roundedRect: NSRect(x: 230 * u, y: 238 * u, width: 564 * u, height: 34 * u),
                 xRadius: 17 * u, yRadius: 17 * u).fill()

    // Printed layers: stacked rounded bars, a little narrower going up, like a vase growing.
    let layers: [(w: CGFloat, alpha: CGFloat)] = [(430, 1), (410, 1), (392, 1), (380, 0.96), (372, 0.9)]
    var y: CGFloat = 288
    for l in layers {
        let r = NSRect(x: (1024 - l.w) / 2 * u, y: y * u, width: l.w * u, height: 58 * u)
        NSColor.white.withAlphaComponent(l.alpha).setFill()
        NSBezierPath(roundedRect: r, xRadius: 29 * u, yRadius: 29 * u).fill()
        y += 70
    }

    // Nozzle above the newest layer, with a drop of plastic.
    let nozzle = NSBezierPath()
    nozzle.move(to: NSPoint(x: 432 * u, y: 760 * u))
    nozzle.line(to: NSPoint(x: 592 * u, y: 760 * u))
    nozzle.line(to: NSPoint(x: 540 * u, y: 672 * u))
    nozzle.line(to: NSPoint(x: 484 * u, y: 672 * u))
    nozzle.close()
    NSColor(srgbRed: 0.98, green: 0.80, blue: 0.36, alpha: 1).setFill()
    nozzle.fill()
    NSColor(srgbRed: 0.98, green: 0.80, blue: 0.36, alpha: 1).setFill()
    NSBezierPath(roundedRect: NSRect(x: 410 * u, y: 760 * u, width: 204 * u, height: 52 * u),
                 xRadius: 14 * u, yRadius: 14 * u).fill()
    NSBezierPath(ovalIn: NSRect(x: 497 * u, y: 640 * u, width: 30 * u, height: 30 * u)).fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! draw(px).write(to: set.appendingPathComponent("icon_\(name).png"))
}
print(set.path)
