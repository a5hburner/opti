// Draws Opti's app icon into an .iconset folder: a dark indigo tile with a speed-gauge dial —
// an arc that runs from green to orange, tick marks, and a glowing needle.
// Usage: swift scripts/make_icon.swift <out.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r, green: g, blue: b, alpha: a)
}
func gradient(_ colors: [CGColor], _ locs: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: locs)!
}

// Arc colors: green → yellow → orange.
let stops: [[CGFloat]] = [[0.2, 0.95, 0.6], [1.0, 0.85, 0.25], [1.0, 0.45, 0.2]]
func arcColor(_ t: CGFloat) -> CGColor {
    let (a, b, u) = t < 0.5 ? (stops[0], stops[1], t * 2) : (stops[1], stops[2], (t - 0.5) * 2)
    return rgb(a[0] + (b[0] - a[0]) * u, a[1] + (b[1] - a[1]) * u, a[2] + (b[2] - a[2]) * u)
}

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let ns = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ns
    let ctx = ns.cgContext

    let s = CGFloat(px)
    let inset = s * 0.1
    let tile = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let w = tile.width
    let center = CGPoint(x: s / 2, y: s / 2)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: w * 0.225, cornerHeight: w * 0.225, transform: nil)

    // Drop shadow under the tile.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: rgb(0, 0, 0, 0.4))
    ctx.addPath(tilePath); ctx.setFillColor(rgb(0.04, 0.04, 0.12)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tilePath); ctx.clip()

    // Background.
    ctx.drawRadialGradient(gradient([rgb(0.16, 0.14, 0.38), rgb(0.04, 0.04, 0.12)], [0, 1]),
                           startCenter: CGPoint(x: center.x, y: center.y + w * 0.1), startRadius: 0,
                           endCenter: center, endRadius: w * 0.75, options: [.drawsAfterEndLocation])

    let c = CGPoint(x: center.x, y: center.y - w * 0.03)   // dial sits slightly low
    let R = w * 0.3, lw = w * 0.075
    let a0 = CGFloat.pi * 1.25, sweep = CGFloat.pi * 1.5   // 225° clockwise to -45°
    let value: CGFloat = 0.78

    // Track.
    ctx.setStrokeColor(rgb(1, 1, 1, 0.1)); ctx.setLineWidth(lw); ctx.setLineCap(.round)
    ctx.addArc(center: c, radius: R, startAngle: a0, endAngle: a0 - sweep, clockwise: true); ctx.strokePath()

    // Glowing value arc, drawn in small segments so the color can change along it.
    let n = 120
    ctx.setLineCap(.butt)
    for i in 0..<n {
        let t0 = CGFloat(i) / CGFloat(n) * value, t1 = CGFloat(i + 1) / CGFloat(n) * value
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: lw * 0.9, color: arcColor(t0 / value))
        ctx.setStrokeColor(arcColor(t0 / value))
        ctx.addArc(center: c, radius: R, startAngle: a0 - t0 * sweep, endAngle: a0 - t1 * sweep - 0.004, clockwise: true)
        ctx.strokePath()
        ctx.restoreGState()
    }
    let capPoint = CGPoint(x: c.x + R * cos(a0), y: c.y + R * sin(a0))
    ctx.setFillColor(arcColor(0))
    ctx.fillEllipse(in: CGRect(x: capPoint.x - lw / 2, y: capPoint.y - lw / 2, width: lw, height: lw))

    // Tick marks (skipped at tiny sizes where they'd turn to mush).
    if px >= 32 {
        ctx.setStrokeColor(rgb(1, 1, 1, 0.45)); ctx.setLineWidth(max(1, w * 0.012)); ctx.setLineCap(.round)
        for i in 0...10 {
            let a = a0 - CGFloat(i) / 10 * sweep
            let r1 = R - lw * 1.05, r2 = R - lw * (i % 5 == 0 ? 1.75 : 1.45)
            ctx.move(to: CGPoint(x: c.x + r1 * cos(a), y: c.y + r1 * sin(a)))
            ctx.addLine(to: CGPoint(x: c.x + r2 * cos(a), y: c.y + r2 * sin(a)))
        }
        ctx.strokePath()
    }

    // Needle.
    let na = a0 - value * sweep
    let tip = CGPoint(x: c.x + (R - lw * 0.6) * cos(na), y: c.y + (R - lw * 0.6) * sin(na))
    let base = w * 0.035
    let needle = CGMutablePath()
    needle.move(to: tip)
    needle.addLine(to: CGPoint(x: c.x + base * cos(na + .pi / 2), y: c.y + base * sin(na + .pi / 2)))
    needle.addLine(to: CGPoint(x: c.x + base * cos(na - .pi / 2), y: c.y + base * sin(na - .pi / 2)))
    needle.closeSubpath()
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: w * 0.05, color: rgb(1, 0.55, 0.25))
    ctx.addPath(needle); ctx.setFillColor(rgb(1, 0.97, 0.92)); ctx.fillPath()
    ctx.restoreGState()

    // Hub.
    ctx.setFillColor(rgb(0.95, 0.95, 1))
    ctx.fillEllipse(in: CGRect(x: c.x - w * 0.055, y: c.y - w * 0.055, width: w * 0.11, height: w * 0.11))
    ctx.setFillColor(rgb(0.16, 0.14, 0.38))
    ctx.fillEllipse(in: CGRect(x: c.x - w * 0.025, y: c.y - w * 0.025, width: w * 0.05, height: w * 0.05))

    // Top sheen and rim.
    ctx.drawLinearGradient(gradient([rgb(1, 1, 1, 0.12), rgb(1, 1, 1, 0)], [0, 1]),
                           start: CGPoint(x: center.x, y: tile.maxY), end: center, options: [])
    ctx.addPath(tilePath)
    ctx.setStrokeColor(rgb(0.6, 0.6, 1, 0.35)); ctx.setLineWidth(max(1, s * 0.008)); ctx.strokePath()
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try! render(base).write(to: out.appendingPathComponent("icon_\(base)x\(base).png"))
    try! render(base * 2).write(to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
