// Draws MicLock's app icon and writes Icon/AppIcon.icns.
// Usage: swift Icon/make-icon.swift   (run from the repo root)
//
// A padlock whose body has a sound wave cut out of it: the mic stays locked to your Mac.
// Flat, filled shapes with clean edges; the system adds lighting and shadows.

import AppKit

let canvas: CGFloat = 1024
// macOS icon grid: 824 pt rounded square centred in a 1024 canvas.
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let top = NSColor(srgbRed: 0.40, green: 0.45, blue: 1.00, alpha: 1)    // #6673FF
let bottom = NSColor(srgbRed: 0.17, green: 0.15, blue: 0.62, alpha: 1) // #2B269E
let gradient = NSGradient(starting: bottom, ending: top)!

func draw(in ctx: NSGraphicsContext) {
    NSGraphicsContext.current = ctx
    // Background tile
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
    gradient.draw(in: tilePath, angle: 90)

    // Shackle: a thick U above the body, slightly translucent for depth.
    let cx: CGFloat = 512, legTop: CGFloat = 640, r: CGFloat = 140, stroke: CGFloat = 64
    let shackle = NSBezierPath()
    shackle.move(to: NSPoint(x: cx - r, y: 500))
    shackle.line(to: NSPoint(x: cx - r, y: legTop))
    shackle.appendArc(withCenter: NSPoint(x: cx, y: legTop), radius: r, startAngle: 180, endAngle: 0, clockwise: true)
    shackle.line(to: NSPoint(x: cx + r, y: 500))
    shackle.lineWidth = stroke
    shackle.lineCapStyle = .round
    NSColor.white.withAlphaComponent(0.78).setStroke()
    shackle.stroke()

    // Body
    let body = NSRect(x: 282, y: 200, width: 460, height: 340)
    NSColor.white.setFill()
    NSBezierPath(roundedRect: body, xRadius: 76, yRadius: 76).fill()

    // Sound wave cut out of the body, filled with the background gradient.
    let heights: [CGFloat] = [0.34, 0.68, 1.0, 0.68, 0.34].map { $0 * 196 }
    let barW: CGFloat = 38, gap: CGFloat = 30
    let total = CGFloat(heights.count) * barW + CGFloat(heights.count - 1) * gap
    var x = cx - total / 2
    let midY = body.midY
    let wave = NSBezierPath()
    for h in heights {
        wave.append(NSBezierPath(roundedRect: NSRect(x: x, y: midY - h / 2, width: barW, height: h),
                                 xRadius: barW / 2, yRadius: barW / 2))
        x += barW + gap
    }
    NSGraphicsContext.saveGraphicsState()
    wave.addClip()
    gradient.draw(in: tile, angle: 90)
    NSGraphicsContext.restoreGraphicsState()
}

func png(size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: canvas, height: canvas)
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    ctx.imageInterpolation = .high
    draw(in: ctx)
    return rep.representation(using: .png, properties: [:])!
}

let fm = FileManager.default
let iconset = "Icon/AppIcon.iconset"
try? fm.removeItem(atPath: iconset)
try! fm.createDirectory(atPath: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try! png(size: base).write(to: URL(fileURLWithPath: "\(iconset)/icon_\(base)x\(base).png"))
    try! png(size: base * 2).write(to: URL(fileURLWithPath: "\(iconset)/icon_\(base)x\(base)@2x.png"))
}
try! png(size: 1024).write(to: URL(fileURLWithPath: "Icon/AppIcon-1024.png"))

let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset, "-o", "Icon/AppIcon.icns"]
try! p.run()
p.waitUntilExit()
try? fm.removeItem(atPath: iconset)
print(p.terminationStatus == 0 ? "Wrote Icon/AppIcon.icns" : "iconutil failed")
