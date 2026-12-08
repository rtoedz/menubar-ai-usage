#!/usr/bin/swift
// Generates the DMG installer window background (600×400).
// Run from the project root:  swift scripts/generate_dmg_background.swift
// Output: Resources/dmg-background.png
//
// Finder positions icons in a TOP-LEFT coordinate space; AppKit draws in a
// BOTTOM-LEFT space. The icon centres below (app 160,200 · Applications 440,200)
// are expressed in Finder coords and converted with (H - y) when drawing, so the
// arrow lines up with the icons placed by make_dmg.sh.

import AppKit

let W: CGFloat = 600
let H: CGFloat = 400

// Icon centres in Finder (top-left) coords — must match make_dmg.sh positions.
let appCenter = NSPoint(x: 160, y: 200)
let appsCenter = NSPoint(x: 440, y: 200)

let orange = NSColor(calibratedRed: 1.00, green: 0.62, blue: 0.04, alpha: 1)
let teal = NSColor(calibratedRed: 0.24, green: 0.80, blue: 0.72, alpha: 1)

func flip(_ y: CGFloat) -> CGFloat { H - y }

let image = NSImage(size: NSSize(width: W, height: H))
image.lockFocus()

// ── Background gradient (matches the app's dark card theme) ──────────────────
NSGradient(
    starting: NSColor(calibratedRed: 0.09, green: 0.09, blue: 0.11, alpha: 1),
    ending:   NSColor(calibratedRed: 0.05, green: 0.05, blue: 0.07, alpha: 1)
)!.draw(in: NSRect(x: 0, y: 0, width: W, height: H), angle: -90)

// ── Soft glows, orange (Claude) left and teal (Codex) right ──────────────────
func glow(_ center: NSPoint, _ color: NSColor) {
    let p = NSPoint(x: center.x, y: flip(center.y))
    NSGradient(starting: color.withAlphaComponent(0.13), ending: color.withAlphaComponent(0))!
        .draw(fromCenter: p, radius: 0, toCenter: p, radius: 170, options: [])
}
glow(appCenter, orange)
glow(appsCenter, teal)

// ── Subtle drop-zone platforms behind each icon ─────────────────────────────
func platform(_ center: NSPoint) {
    let r: CGFloat = 80
    let rect = NSRect(x: center.x - r, y: flip(center.y) - r, width: r * 2, height: r * 2)
    NSColor(white: 1, alpha: 0.035).setFill()
    NSBezierPath(roundedRect: rect, xRadius: 26, yRadius: 26).fill()
}
platform(appCenter)
platform(appsCenter)

// Finder draws icon labels in dark text it won't let us recolor; give them a
// light pill so they stay readable on the dark background.
func labelPill(_ center: NSPoint, width: CGFloat) {
    let h: CGFloat = 20
    let rect = NSRect(x: center.x - width / 2, y: flip(center.y + 83) - h / 2, width: width, height: h)
    NSColor(white: 1, alpha: 0.82).setFill()
    NSBezierPath(roundedRect: rect, xRadius: h / 2, yRadius: h / 2).fill()
}
labelPill(appCenter, width: 84)
labelPill(appsCenter, width: 104)

// ── Applications folder icon ────────────────────────────────────────────────
// The live /Applications symlink renders blank in DMG windows on recent macOS,
// so the real folder icon is painted here and the (invisible) symlink is placed
// on top by make_dmg.sh as the actual drop target.
let appsIcon = NSWorkspace.shared.icon(forFile: "/Applications")
let iconSize: CGFloat = 128
appsIcon.draw(in: NSRect(x: appsCenter.x - iconSize / 2,
                         y: flip(appsCenter.y) - iconSize / 2,
                         width: iconSize, height: iconSize))

// ── Arrow (app → Applications) ──────────────────────────────────────────────
let midY = flip(200)
let x1 = appCenter.x + 88        // just past the app icon's right edge
let x2 = appsCenter.x - 88       // just before the Applications icon
// Dotted shaft fading orange → teal, then a teal chevron.
let dots = 7
for i in 0..<dots {
    let f = CGFloat(i) / CGFloat(dots - 1)
    let x = x1 + 4 + f * (x2 - x1 - 30)
    let color = orange.blended(withFraction: f, of: teal)!
    color.setFill()
    let r: CGFloat = 4
    NSBezierPath(ovalIn: NSRect(x: x - r, y: midY - r, width: r * 2, height: r * 2)).fill()
}
let head = NSBezierPath()
head.move(to: NSPoint(x: x2 - 18, y: midY + 13))
head.line(to: NSPoint(x: x2, y: midY))
head.line(to: NSPoint(x: x2 - 18, y: midY - 13))
head.lineWidth = 6
head.lineCapStyle = .round
head.lineJoinStyle = .round
teal.setStroke()
head.stroke()

// ── Text ─────────────────────────────────────────────────────────────────────
func drawText(_ s: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, finderY: CGFloat) {
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: color,
        .paragraphStyle: style,
    ]
    let str = NSAttributedString(string: s, attributes: attrs)
    let textH = str.size().height
    str.draw(in: NSRect(x: 0, y: flip(finderY) - textH / 2, width: W, height: textH))
}

drawText("Install AI Usage", size: 26, weight: .bold,
         color: .white, finderY: 52)
drawText("Claude + Codex limits in your menu bar",
         size: 13, weight: .medium,
         color: NSColor(white: 1, alpha: 0.5), finderY: 84)
drawText("Drag AI Usage onto the Applications folder",
         size: 13, weight: .regular,
         color: NSColor(white: 1, alpha: 0.6), finderY: 318)
drawText("First launch: System Settings › Privacy & Security › Open Anyway",
         size: 11, weight: .regular,
         color: NSColor(white: 1, alpha: 0.35), finderY: 350)

image.unlockFocus()

// ── Write PNG ────────────────────────────────────────────────────────────────
let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
let rep = NSBitmapImageRep(cgImage: cg)
rep.size = NSSize(width: W, height: H)
let png = rep.representation(using: .png, properties: [:])!
let dest = URL(fileURLWithPath: "Resources/dmg-background.png")
try! png.write(to: dest)
print("✅ Written \(dest.path)")
