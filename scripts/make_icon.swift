#!/usr/bin/env swift
import AppKit

// Generates an AppIcon.iconset directory. Usage: make_icon.swift <outputDir>
let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("Usage: make_icon.swift <outputDir>\n", stderr)
    exit(2)
}
let outputDir = URL(fileURLWithPath: args[1], isDirectory: true)
let iconset = outputDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)
let fm = FileManager.default
try? fm.removeItem(at: iconset)
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)

func drawIcon(size: Int) -> Data? {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }
    guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let cg = context.cgContext
    let scale = CGFloat(size) / 1024.0
    cg.scaleBy(x: scale, y: scale)
    cg.setAllowsAntialiasing(true)
    cg.setShouldAntialias(true)

    // Background rounded square.
    let bgPath = NSBezierPath(roundedRect: NSRect(x: 70, y: 70, width: 884, height: 884), xRadius: 200, yRadius: 200)
    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.34, green: 0.85, blue: 0.47, alpha: 1.0),
        NSColor(calibratedRed: 0.10, green: 0.63, blue: 0.35, alpha: 1.0)
    ])
    gradient?.draw(in: bgPath, angle: -80)

    // Subtle inner highlight ring.
    NSColor.white.withAlphaComponent(0.16).setStroke()
    let ring = NSBezierPath(roundedRect: NSRect(x: 96, y: 96, width: 832, height: 832), xRadius: 180, yRadius: 180)
    ring.lineWidth = 10
    ring.stroke()

    // Speech-bubble face (white rounded rect + tail).
    let bubble = NSBezierPath(roundedRect: NSRect(x: 206, y: 286, width: 612, height: 468), xRadius: 150, yRadius: 150)
    let tail = NSBezierPath()
    tail.move(to: NSPoint(x: 300, y: 330))
    tail.line(to: NSPoint(x: 240, y: 196))
    tail.line(to: NSPoint(x: 430, y: 300))
    tail.close()
    NSColor.white.setFill()
    bubble.fill()
    tail.fill()

    // Eyes.
    let eyeColor = NSColor(calibratedRed: 0.08, green: 0.50, blue: 0.30, alpha: 1.0)
    eyeColor.setFill()
    NSBezierPath(ovalIn: NSRect(x: 372, y: 512, width: 76, height: 92)).fill()
    NSBezierPath(ovalIn: NSRect(x: 576, y: 512, width: 76, height: 92)).fill()

    // Smile.
    eyeColor.setStroke()
    let smile = NSBezierPath()
    smile.move(to: NSPoint(x: 376, y: 440))
    smile.curve(to: NSPoint(x: 648, y: 440), controlPoint1: NSPoint(x: 436, y: 342), controlPoint2: NSPoint(x: 588, y: 342))
    smile.lineWidth = 48
    smile.lineCapStyle = .round
    smile.stroke()

    // Small sparkle at the top-right.
    let sparkle = NSBezierPath()
    let center = NSPoint(x: 792, y: 780)
    let outer: CGFloat = 82
    let inner: CGFloat = 30
    for i in 0..<8 {
        let angle = CGFloat(i) * .pi / 4
        let r = i % 2 == 0 ? outer : inner
        let point = NSPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r)
        if i == 0 { sparkle.move(to: point) } else { sparkle.line(to: point) }
    }
    sparkle.close()
    NSColor(calibratedRed: 1.0, green: 0.86, blue: 0.30, alpha: 1.0).setFill()
    sparkle.fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let specs: [(String, Int)] = [
    ("icon_16x16", 16),
    ("icon_16x16@2x", 32),
    ("icon_32x32", 32),
    ("icon_32x32@2x", 64),
    ("icon_128x128", 128),
    ("icon_128x128@2x", 256),
    ("icon_256x256", 256),
    ("icon_256x256@2x", 512),
    ("icon_512x512", 512),
    ("icon_512x512@2x", 1024)
]
for (name, size) in specs {
    guard let data = drawIcon(size: size) else {
        fputs("Failed to render \(name)\n", stderr)
        exit(1)
    }
    try data.write(to: iconset.appendingPathComponent("\(name).png"))
}
print("iconset written to \(iconset.path)")
