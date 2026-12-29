import AppKit
import MeshCore

extension Health {
    var colour: NSColor { switch self { case .good: .systemGreen; case .weak: .systemOrange; case .down: .systemRed; case .paused: .secondaryLabelColor } }
    var words: String { switch self { case .good: "Steady"; case .weak: "Losing some packets or slow to answer"; case .down: "Connection dropped"; case .paused: "Not watching" } }

    /// Three linked units, as on the app's own icon, so that it is not taken for the Mac's WiFi symbol.
    /// The shape changes too, so the state does not rest on colour alone: an exclamation mark or a cross in place of the lower link, or hollow units.
    var icon: NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
            let top = NSPoint(x: 10, y: 13.6), left = NSPoint(x: 3.4, y: 3.6), right = NSPoint(x: 16.6, y: 3.6)
            colour.set()
            let links = NSBezierPath()
            links.lineWidth = 1.7
            links.lineCapStyle = .round
            links.move(to: left); links.line(to: top)
            links.move(to: top); links.line(to: right)
            if self == .good || self == .paused { links.move(to: left); links.line(to: right) }
            links.stroke()
            for (point, radius) in [(top, 3.6), (left, 2.9), (right, 2.9)] {
                let dot = NSBezierPath(ovalIn: NSRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
                if self == .paused {
                    NSGraphicsContext.current?.compositingOperation = .clear
                    dot.fill()
                    NSGraphicsContext.current?.compositingOperation = .sourceOver
                    let ring = NSBezierPath(ovalIn: dot.bounds.insetBy(dx: 0.75, dy: 0.75))
                    ring.lineWidth = 1.5
                    ring.stroke()
                } else { dot.fill() }
            }
            switch self {
            case .weak:
                NSBezierPath(roundedRect: NSRect(x: 9, y: 3.6, width: 2, height: 4.4), xRadius: 1, yRadius: 1).fill()
                NSBezierPath(ovalIn: NSRect(x: 8.9, y: 0.6, width: 2.2, height: 2.2)).fill()
            case .down:
                let cross = NSBezierPath()
                cross.lineWidth = 1.8
                cross.lineCapStyle = .round
                cross.move(to: NSPoint(x: 8.2, y: 1.8)); cross.line(to: NSPoint(x: 11.8, y: 5.4))
                cross.move(to: NSPoint(x: 8.2, y: 5.4)); cross.line(to: NSPoint(x: 11.8, y: 1.8))
                cross.stroke()
            default: break
            }
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "MeshWatch: \(words)"
        return image
    }
}
