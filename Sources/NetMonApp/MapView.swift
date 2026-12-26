import DevStyleKit
import NetMonCore
import SwiftUI

/// Draws a computed `MapScene`. What is shown, dimmed, hidden or placed where was decided in the core.
struct MapView: View {
    @Environment(\.dsTheme) private var theme
    let model: AppModel

    var body: some View {
        let scene = model.scene
        let painter = MapPainter(scene: scene, camera: model.camera, theme: theme)
        ZStack {
            Canvas { context, size in painter.draw(in: context, size: size) }
            if let box = model.box {
                Rectangle()
                    .fill(theme.color("accent").opacity(0.12))
                    .overlay { Rectangle().stroke(theme.color("accent"), lineWidth: 1) }
                    .frame(width: box.width, height: box.height)
                    .position(x: box.midX, y: box.midY)
            }
            MapInput(model: model)
        }
        .background(theme.color("bg"))
        .overlay(alignment: .top) { if model.focus == .map { theme.color("accent").frame(height: 2) } }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { model.setMapSize($0) }
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Network map, \(scene.nodes.count) devices. The same devices are in the sidebar lists.")
    }
}

private struct MapPainter {
    /// How strongly a filtered-out node's box, text and links show.
    static let dimmed = 0.22

    let scene: MapScene
    let camera: Camera
    let theme: DSTheme

    func draw(in context: GraphicsContext, size: CGSize) {
        let visible = CGRect(origin: .zero, size: size).insetBy(dx: -40, dy: -40)
        for link in scene.links { draw(link, in: context) }
        let detail = MapScene.Detail(scale: camera.scale)
        for node in scene.nodes {
            let origin = camera.toView(node.frame.origin)
            let frame = CGRect(x: origin.x, y: origin.y, width: node.frame.width * camera.scale, height: node.frame.height * camera.scale)
            if frame.intersects(visible) { draw(node, frame, detail, in: context) }
        }
        for label in scene.labels {
            let text = Text(label.text).font(theme.mono()).foregroundStyle(theme.color("muted"))
            context.draw(text, at: camera.toView(label.origin), anchor: .bottomLeading)
        }
    }

    private func draw(_ link: MapScene.Link, in context: GraphicsContext) {
        var path = Path()
        path.addLines(link.points.map(camera.toView))
        let width = max(0.75, link.width * min(1, camera.scale + 0.3))
        let style = StrokeStyle(lineWidth: width, lineJoin: .round, dash: link.isOld ? [5, 4] : [])
        context.stroke(path, with: .color(theme.color(link.health).opacity(link.isDimmed ? Self.dimmed : 0.75)), style: style)
    }

    private func draw(_ node: MapScene.Node, _ frame: CGRect, _ detail: MapScene.Detail, in context: GraphicsContext) {
        let radius = node.isRounded ? min(frame.height / 2.6, 14) : 1.5
        let box = Path(roundedRect: frame, cornerRadius: radius)
        let status = theme.color(node.health)
        // opaque first, so links never show through
        context.fill(box, with: .color(theme.color("bg")))
        var faded = context
        if node.isDimmed { faded.opacity = Self.dimmed }
        faded.fill(box, with: .color(theme.color("raised")))
        if detail == .status { faded.fill(box, with: .color(status.opacity(0.55))) }
        let style = StrokeStyle(lineWidth: node.health == .down ? 2.5 : 1.5, dash: node.isStale ? [4, 3] : [])
        // the status colour stays readable on a dimmed node
        context.stroke(box, with: .color(status.opacity(node.isDimmed ? 0.55 : 1)), style: style)
        if node.isMatch {
            let halo = Path(roundedRect: frame.insetBy(dx: -2.5, dy: -2.5), cornerRadius: radius + 2)
            context.fill(box, with: .color(theme.filterHighlight.opacity(0.16)))
            context.stroke(halo, with: .color(theme.filterHighlight), lineWidth: 2.5)
        }
        if node.isSelected {
            let ring = Path(roundedRect: frame.insetBy(dx: node.isMatch ? -6 : -4, dy: node.isMatch ? -6 : -4), cornerRadius: radius + 3)
            context.stroke(ring, with: .color(theme.color("accent")), lineWidth: 2)
        }
        guard detail != .status else { return }

        var inside = faded
        let padded = frame.insetBy(dx: 5, dy: 1)
        inside.clip(to: Path(padded))
        let profileSize = theme.size("mono-size")
        if detail == .names {
            let size = min(profileSize * 0.8, frame.height * 0.62)
            inside.draw(text(node.title, size, "fg"), at: CGPoint(x: padded.minX, y: frame.midY), anchor: .leading)
            return
        }
        // sizes follow the zoom, and never outgrow the box
        let unit = min(profileSize / 14, 1.05) * camera.scale
        inside.draw(text(node.title, 11.5 * unit, "fg"), at: CGPoint(x: padded.minX, y: frame.minY + frame.height * 0.21), anchor: .leading)
        for (index, line) in node.lines.enumerated() where !line.isEmpty {
            let y = frame.minY + frame.height * (0.53 + 0.28 * CGFloat(index))
            inside.draw(text(line, 9.5 * unit, "muted"), at: CGPoint(x: padded.minX, y: y), anchor: .leading)
        }
    }

    private func text(_ string: String, _ size: CGFloat, _ color: String) -> Text {
        Text(string)
            .font(theme.font("mono-font", sizeToken: "mono-size", scale: size / max(1, theme.size("mono-size"))))
            .foregroundStyle(theme.color(color))
    }
}
