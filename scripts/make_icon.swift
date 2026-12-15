// Draws Legacy GX Slicer's app icon (original artwork): a cube cut into printed layers, the newest
// one edged in blue, on a near-black tile.
// Run: swift scripts/make_icon.swift OUT_DIR  → OUT_DIR/AppIcon.iconset/*.png
//      iconutil -c icns OUT_DIR/AppIcon.iconset -o Resources/AppIcon.icns
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "build")
let set = out.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)

func colour(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
             blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let u = CGFloat(px) / 1024   // design units

    // Tile: the macOS icon grid's 824 × 824 rounded square, dark grey fading to near black.
    let tile = NSBezierPath(roundedRect: NSRect(x: 100 * u, y: 100 * u, width: 824 * u, height: 824 * u),
                            xRadius: 185 * u, yRadius: 185 * u)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
    shadow.shadowBlurRadius = 18 * u
    shadow.shadowOffset = NSSize(width: 0, height: -8 * u)
    shadow.set()
    colour(0x1A1B1E).setFill()
    tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [colour(0x2E3036), colour(0x131416)])!.draw(in: tile, angle: -90)
    colour(0xFFFFFF, 0.07).setStroke()
    tile.lineWidth = 3 * u
    tile.stroke()

    func fill(_ points: [(CGFloat, CGFloat)], _ c: NSColor) {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: points[0].0 * u, y: points[0].1 * u))
        for q in points.dropFirst() { p.line(to: NSPoint(x: q.0 * u, y: q.1 * u)) }
        p.close()
        c.setFill()
        p.fill()
    }

    // Isometric cube in five slabs with dark gaps between them; the top slab's sides are blue.
    let cx: CGFloat = 512, bottom: CGFloat = 210, w: CGFloat = 250, hw: CGFloat = 144
    let slabs = 5, gap: CGFloat = 16, height: CGFloat = 330
    let t = (height - gap * CGFloat(slabs - 1)) / CGFloat(slabs)
    for i in 0..<slabs {
        let z0 = bottom + CGFloat(i) * (t + gap), z1 = z0 + t
        let top = i == slabs - 1
        fill([(cx, z0), (cx - w, z0 + hw), (cx - w, z1 + hw), (cx, z1)], top ? colour(0x2563C9) : colour(0x5C616B))
        fill([(cx, z0), (cx + w, z0 + hw), (cx + w, z1 + hw), (cx, z1)], top ? colour(0x3D8BFF) : colour(0x8A909A))
        if top { fill([(cx, z1), (cx - w, z1 + hw), (cx, z1 + 2 * hw), (cx + w, z1 + hw)], colour(0xC9CDD3)) }
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! draw(px).write(to: set.appendingPathComponent("icon_\(name).png"))
}
print(set.path)
