#!/usr/bin/swift
// Generates the full AppIcon.iconset (16–1024 px): two concentric usage rings,
// orange (Claude) outside and teal (Codex) inside. No brand marks.
// Run from the project root:  swift scripts/generate_icon.swift
// Then: iconutil -c icns AppIcon.iconset -o Resources/AppIcon.icns

import AppKit

func drawIcon(size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let k = size / 1024
    let c = NSPoint(x: size / 2, y: size / 2)

    // Background: dark rounded square with the macOS icon margin, lit from the top.
    let inset = 100 * k
    let bg = NSRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
    let shape = NSBezierPath(roundedRect: bg, xRadius: 185 * k, yRadius: 185 * k)
    NSGradient(starting: NSColor(calibratedRed: 0.17, green: 0.17, blue: 0.21, alpha: 1),
               ending: NSColor(calibratedRed: 0.06, green: 0.06, blue: 0.08, alpha: 1))!
        .draw(in: shape, angle: -90)
    NSColor(white: 1, alpha: 0.10).setStroke()
    shape.lineWidth = 4 * k
    shape.stroke()

    // Soft glow behind the rings.
    NSGradient(starting: NSColor(calibratedRed: 1.0, green: 0.62, blue: 0.1, alpha: 0.16),
               ending: NSColor(calibratedRed: 1.0, green: 0.62, blue: 0.1, alpha: 0))!
        .draw(fromCenter: c, radius: 0, toCenter: c, radius: 380 * k, options: [])

    func ring(radius: CGFloat, width: CGFloat, fraction: CGFloat, color: NSColor) {
        let track = NSBezierPath()
        track.appendArc(withCenter: c, radius: radius * k, startAngle: 0, endAngle: 360)
        track.lineWidth = width * k
        NSColor(white: 1, alpha: 0.09).setStroke()
        track.stroke()

        let arc = NSBezierPath()
        arc.appendArc(withCenter: c, radius: radius * k, startAngle: 90,
                      endAngle: 90 - 360 * fraction, clockwise: true)
        arc.lineWidth = width * k
        arc.lineCapStyle = .round
        color.setStroke()
        arc.stroke()
    }

    ring(radius: 285, width: 70, fraction: 0.72,
         color: NSColor(calibratedRed: 1.00, green: 0.62, blue: 0.04, alpha: 1))
    ring(radius: 175, width: 70, fraction: 0.45,
         color: NSColor(calibratedRed: 0.24, green: 0.80, blue: 0.72, alpha: 1))

    // Center: a small bar chart, the "usage" mark.
    NSColor(white: 1, alpha: 0.92).setFill()
    let barW = 22 * k, gap = 12 * k
    for (i, h) in [CGFloat(44), 72, 100].enumerated() {
        let x = c.x - (3 * barW + 2 * gap) / 2 + CGFloat(i) * (barW + gap)
        let y = c.y - 50 * k
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: barW, height: h * k), xRadius: 6 * k, yRadius: 6 * k).fill()
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let dir = URL(fileURLWithPath: "AppIcon.iconset")
try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = CGFloat(base * scale)
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        let data = drawIcon(size: px).representation(using: .png, properties: [:])!
        try! data.write(to: dir.appendingPathComponent(name))
    }
}
print("✅ Written \(dir.path)")
