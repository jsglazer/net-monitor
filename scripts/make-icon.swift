// Draws the app icon: a gateway, two switches and their clients, one of them down.
// Usage: swift scripts/make-icon.swift out.png   (1024 × 1024)
import AppKit

let size = 1024
guard let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
) else { exit(1) }
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)

func color(_ hex: Int) -> NSColor {
    NSColor(deviceRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}
let green = color(0x5FD068), red = color(0xFF6B5E), box = color(0x323236)

color(0x141416).setFill()
NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185).fill()

func link(_ from: NSPoint, _ to: NSPoint, _ color: NSColor) {
    let path = NSBezierPath()
    path.move(to: from)
    path.line(to: NSPoint(x: (from.x + to.x) / 2, y: from.y))
    path.line(to: NSPoint(x: (from.x + to.x) / 2, y: to.y))
    path.line(to: to)
    path.lineWidth = 20
    path.lineJoinStyle = .round
    color.setStroke()
    path.stroke()
}

func node(_ center: NSPoint, _ width: CGFloat, _ radius: CGFloat, _ color: NSColor) {
    let path = NSBezierPath(
        roundedRect: NSRect(x: center.x - width / 2, y: center.y - 52, width: width, height: 104),
        xRadius: radius,
        yRadius: radius
    )
    box.setFill()
    path.fill()
    path.lineWidth = 22
    color.setStroke()
    path.stroke()
}

let gateway = NSPoint(x: 270, y: 512)
let switches = [NSPoint(x: 512, y: 660), NSPoint(x: 512, y: 364)]
let clients = [(NSPoint(x: 765, y: 745), 0, green), (NSPoint(x: 765, y: 585), 0, green), (NSPoint(x: 765, y: 364), 1, red)]
switches.forEach { link(gateway, $0, green) }
clients.forEach { link(switches[$0.1], $0.0, $0.2) }
node(gateway, 150, 44, green)
switches.forEach { node($0, 150, 44, green) }
clients.forEach { node($0.0, 130, 8, $0.2) }
try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
