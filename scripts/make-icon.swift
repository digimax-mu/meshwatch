// Draws the MeshWatch icon: the Digimax dark tile, three linked units, one of them the router.
// Usage: swift scripts/make-icon.swift <output.png>
import AppKit
let side = 1024
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                              hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
NSGradient(starting: NSColor(white: 0.04, alpha: 1), ending: NSColor(white: 0.12, alpha: 1))!.draw(in: tile, angle: 90)
let paper = NSColor(red: 1, green: 0.97, blue: 0.94, alpha: 1), red = NSColor(red: 0.89, green: 0.15, blue: 0.18, alpha: 1)
let top = NSPoint(x: 512, y: 690), left = NSPoint(x: 300, y: 350), right = NSPoint(x: 724, y: 350)
let links = NSBezierPath()
links.move(to: left); links.line(to: top); links.line(to: right); links.close()
links.lineWidth = 34; links.lineJoinStyle = .round
paper.setStroke(); links.stroke()
for (point, radius, colour) in [(top, 104.0, red), (left, 74, paper), (right, 74, paper)] {
    colour.setFill()
    NSBezierPath(ovalIn: NSRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)).fill()
}
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
