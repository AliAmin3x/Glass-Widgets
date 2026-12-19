// Draws the app icon (a 2×2 grid of glass tiles on a dusk gradient) and writes AppIcon.iconset.
// Usage: swift scripts/make-icon.swift <output.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    // macOS icon grid: the shape sits inside ~80% of the canvas.
    let inset = s * 0.1
    let body = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = body.width * 0.225
    let shape = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.03, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    ctx.addPath(shape); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    let colors = [NSColor(srgbRed: 0.09, green: 0.10, blue: 0.26, alpha: 1).cgColor,
                  NSColor(srgbRed: 0.29, green: 0.19, blue: 0.47, alpha: 1).cgColor,
                  NSColor(srgbRed: 0.85, green: 0.47, blue: 0.47, alpha: 1).cgColor] as CFArray
    let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: body.minX, y: body.maxY), end: CGPoint(x: body.maxX, y: body.minY), options: [])
    // Four glass tiles.
    let pad = body.width * 0.15, gap = body.width * 0.07
    let tile = (body.width - pad * 2 - gap) / 2
    for r in 0..<2 { for c in 0..<2 {
        let rect = CGRect(x: body.minX + pad + CGFloat(c) * (tile + gap), y: body.minY + pad + CGFloat(r) * (tile + gap),
                          width: tile, height: tile)
        let p = CGPath(roundedRect: rect, cornerWidth: tile * 0.24, cornerHeight: tile * 0.24, transform: nil)
        ctx.addPath(p); ctx.setFillColor(NSColor.white.withAlphaComponent(r == 1 && c == 0 ? 0.34 : 0.2).cgColor); ctx.fillPath()
        ctx.addPath(p); ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.45).cgColor)
        ctx.setLineWidth(max(1, s * 0.006)); ctx.strokePath()
    } }
    // A small ring in the top-left tile, a nod to the gauges.
    let t = CGRect(x: body.minX + pad, y: body.minY + pad + tile + gap, width: tile, height: tile).insetBy(dx: tile * 0.26, dy: tile * 0.26)
    ctx.setLineWidth(tile * 0.09); ctx.setLineCap(.round)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
    ctx.addArc(center: CGPoint(x: t.midX, y: t.midY), radius: t.width / 2, startAngle: .pi / 2, endAngle: .pi / 2 - .pi * 1.4, clockwise: true)
    ctx.strokePath()
    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try! draw(base).write(to: out.appendingPathComponent("icon_\(base)x\(base).png"))
    try! draw(base * 2).write(to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
