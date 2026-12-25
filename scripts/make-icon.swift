// Draws the net-monitor app icon with CoreGraphics, in the style of DevData's and DevText's.
//
//   swift scripts/make-icon.swift Sources/NetMonApp/Assets.xcassets
//
// Design: black tile with a faint grid, circuit traces, and a glowing lime window that holds a network: a gateway
// with three branches, one of them down and red. The red branch carries on out of the window as a red trace.
import AppKit

guard CommandLine.arguments.count == 2, let space = CGColorSpace(name: CGColorSpace.sRGB) else {
    FileHandle.standardError.write(Data("usage: swift make-icon.swift <Assets.xcassets>\n".utf8))
    exit(1)
}
let iconSet = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).appendingPathComponent("AppIcon.appiconset")

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}
func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath { CGPath(
    roundedRect: rect,
    cornerWidth: radius,
    cornerHeight: radius,
    transform: nil
) }

let lime: UInt32 = 0xB6FF2E, limeDeep: UInt32 = 0x7DB81C, red: UInt32 = 0xFF3B30, redDeep: UInt32 = 0xC4261D
let top: UInt32 = 0x0C0D0B, bottom: UInt32 = 0x000000, panel: UInt32 = 0x070905, white: UInt32 = 0xFBFFF0

/// `scale` is pixels per design unit: CoreGraphics shadows ignore the transform, so they scale by hand.
/// `small` draws only the network, larger, for 32 pixels and below.
func draw(_ ctx: CGContext, scale: CGFloat, small: Bool) {
    func glowing(_ blur: CGFloat, _ hex: UInt32, _ body: () -> Void) {
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: blur * scale, color: color(hex))
        body()
        ctx.restoreGState()
    }
    func stroke(_ path: CGPath, _ c: CGColor, _ width: CGFloat) {
        ctx.addPath(path)
        ctx.setStrokeColor(c)
        ctx.setLineWidth(width)
        ctx.strokePath()
    }
    func fill(_ path: CGPath, _ c: CGColor) {
        ctx.addPath(path)
        ctx.setFillColor(c)
        ctx.fillPath()
    }
    func line(_ points: [CGPoint], _ c: CGColor, _ width: CGFloat) {
        let path = CGMutablePath()
        path.addLines(between: points)
        stroke(path, c, width)
    }

    ctx.translateBy(x: 0, y: 1024)
    ctx.scaleBy(x: 1, y: -1)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12 * scale), blur: 28 * scale, color: color(0, 0.45))
    fill(rounded(tile, 185), color(bottom))
    ctx.restoreGState()
    ctx.addPath(rounded(tile, 185))
    ctx.clip()
    if let shade = CGGradient(colorsSpace: space, colors: [color(top), color(bottom)] as CFArray, locations: [0, 0.75]) {
        ctx.drawLinearGradient(shade, start: pt(0, tile.minY), end: pt(0, tile.maxY), options: .drawsAfterEndLocation)
    }
    func halo(_ hex: UInt32, _ alpha: CGFloat, _ center: CGPoint, _ radius: CGFloat) {
        let colors = [color(hex, alpha), color(hex, 0)] as CFArray
        guard let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) else { return }
        ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }
    halo(lime, 0.10, pt(480, 470), 430)
    halo(red, 0.26, pt(730, 690), 300)

    let window = CGRect(x: 256, y: 268, width: 512, height: 480)
    let header: CGFloat = 78
    if !small {
        for g in stride(from: tile.minX, through: tile.maxX, by: 64) {
            line([pt(g, tile.minY), pt(g, tile.maxY)], color(lime, 0.055), 2)
            line([pt(tile.minX, g), pt(tile.maxX, g)], color(lime, 0.055), 2)
        }
        let traces: [(points: [CGPoint], isDown: Bool)] = [
            ([pt(256, 410), pt(218, 410), pt(182, 374)], false), ([pt(256, 547), pt(172, 547)], false),
            ([pt(256, 660), pt(218, 660), pt(182, 696)], false), ([pt(768, 430), pt(806, 430), pt(842, 394)], false),
            ([pt(768, 547), pt(852, 547)], false), ([pt(768, 664), pt(806, 664), pt(842, 700)], true),
            ([pt(430, 748), pt(430, 842)], false), ([pt(594, 748), pt(594, 842)], false)
        ]
        for trace in traces {
            line(trace.points, color(trace.isDown ? redDeep : limeDeep, 0.9), 11)
            guard let end = trace.points.last else { continue }
            let ring = CGPath(ellipseIn: CGRect(x: end.x - 18, y: end.y - 18, width: 36, height: 36), transform: nil)
            fill(ring, color(bottom))
            if trace.isDown {
                glowing(26, red) { stroke(ring, color(red), 10) }
            } else {
                stroke(ring, color(lime), 9)
            }
        }
        fill(rounded(window, 44), color(panel, 0.96))
        ctx.saveGState()
        ctx.addPath(rounded(window, 44))
        ctx.clip()
        ctx.setFillColor(color(lime, 0.16))
        ctx.fill(CGRect(x: window.minX, y: window.minY, width: window.width, height: header))
        halo(red, 0.30, pt(676, 664), 170)
        ctx.restoreGState()
        line([pt(window.minX, window.minY + header), pt(window.maxX, window.minY + header)], color(lime, 0.8), 8)
        for index in 0..<3 {
            let dot = CGRect(x: window.minX + 44 + CGFloat(index) * 46, y: window.minY + header / 2 - 11, width: 22, height: 22)
            fill(CGPath(ellipseIn: dot, transform: nil), color(lime, 0.9))
        }
        glowing(30, lime) { stroke(rounded(window, 44), color(lime), 13) }
    }

    // the network
    let gateway = small ? pt(290, 512) : pt(362, 547)
    let trunk: CGFloat = small ? 490 : 508
    let end: CGFloat = small ? 730 : 672
    let spread: CGFloat = small ? 236 : 117
    let width: CGFloat = small ? 58 : 28
    let node = small ? CGSize(width: 170, height: 150) : CGSize(width: 96, height: 72)
    func branch(_ y: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.move(to: gateway)
        path.addArc(tangent1End: pt(trunk, gateway.y), tangent2End: pt(trunk, y), radius: y == gateway.y ? 0 : 30)
        if y != gateway.y { path.addArc(tangent1End: pt(trunk, y), tangent2End: pt(end, y), radius: 30) }
        path.addLine(to: pt(end, y))
        return path
    }
    func box(_ y: CGFloat) -> CGPath {
        rounded(CGRect(x: end - node.width / 2, y: y - node.height / 2, width: node.width, height: node.height), small ? 34 : 18)
    }
    let rows = [gateway.y + spread, gateway.y - spread, gateway.y]
    for (index, y) in rows.enumerated() {
        let isDown = index == 0
        glowing(40, isDown ? red : lime) { stroke(branch(y), color(isDown ? red : white), width) }
    }
    for (index, y) in rows.enumerated() {
        let hex = index == 0 ? red : lime
        glowing(44, hex) { fill(box(y), color(hex)) }
    }
    let radius: CGFloat = small ? 112 : 58
    let circle = CGPath(
        ellipseIn: CGRect(x: gateway.x - radius, y: gateway.y - radius, width: 2 * radius, height: 2 * radius),
        transform: nil
    )
    glowing(46, lime) { fill(circle, color(white)) }
    if !small {
        let core = CGPath(ellipseIn: CGRect(x: gateway.x - 25, y: gateway.y - 25, width: 50, height: 50), transform: nil)
        fill(core, color(panel))
    }
}

for size in [16, 32, 64, 128, 256, 512, 1024] {
    guard let ctx = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { exit(1) }
    let scale = CGFloat(size) / 1024
    ctx.scaleBy(x: scale, y: scale)
    draw(ctx, scale: scale, small: size <= 32)
    guard let image = ctx.makeImage(),
          let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { exit(1) }
    try png.write(to: iconSet.appendingPathComponent("AppIcon-\(size).png"))
}
