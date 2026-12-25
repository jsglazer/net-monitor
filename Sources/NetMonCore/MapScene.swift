import CoreGraphics
import Foundation

/// The map as shapes and text. The view draws this and decides nothing.
public struct MapScene: Equatable, Sendable {
    /// How much each node shows. Zooming in reveals more (D11).
    public enum Detail: Equatable, Sendable {
        case status, names, full

        public init(scale: CGFloat) {
            self = scale < 0.38 ? .status : scale < 0.8 ? .names : .full
        }
    }

    public struct Node: Equatable, Sendable, Identifiable {
        public var mac: MACAddress
        public var frame: CGRect
        /// Infrastructure is rounded; clients are square.
        public var isRounded: Bool
        public var health: Health
        public var isStale: Bool
        public var isDimmed: Bool
        public var isSelected: Bool
        public var title: String
        /// The IP, then the status and rates.
        public var lines: [String]
        public var id: MACAddress { mac }
    }

    public struct Link: Equatable, Sendable {
        public var child: MACAddress
        public var points: [CGPoint]
        public var health: Health
        public var isDimmed: Bool
        /// The link is the last known one, not a current reading.
        public var isOld: Bool
        /// Thicker for more traffic. The thinnest line also stands for "no rate".
        public var width: CGFloat
    }

    public struct Label: Equatable, Sendable {
        public var text: String
        /// The bottom-left corner.
        public var origin: CGPoint
    }

    public enum Direction: Sendable { case left, right, up, down }

    public private(set) var nodes: [Node] = []
    public private(set) var links: [Link] = []
    public private(set) var labels: [Label] = []
    public private(set) var bounds: CGRect = .zero

    public init() {}

    init(
        _ model: NetworkModel, _ views: [MACAddress: DeviceView], filter: FilterResult,
        hidden: Set<MACAddress>, selection: MACAddress?, at now: Date
    ) {
        let topology = model.topology
        var frames: [MACAddress: CGRect] = [:]
        for mac in views.keys { frames[mac] = model.layout.frame(of: mac, isHub: topology.isHub(mac)) }
        // hidden nodes keep their place, so showing them again moves nothing
        bounds = frames.values.reduce(CGRect.null) { $0.union($1) }
        if bounds.isNull { bounds = .zero }

        for (mac, view) in views.sorted(by: { $0.key < $1.key }) where !hidden.contains(mac) {
            guard let frame = frames[mac] else { continue }
            nodes.append(Node(
                mac: mac, frame: frame, isRounded: view.isInfrastructure, health: view.status.health,
                isStale: view.status.isStale, isDimmed: filter.isDimmed(mac), isSelected: mac == selection, title: view.name,
                lines: [view.ip ?? "no IP", view.mapText]
            ))
            guard let parent = topology.parents[mac], !hidden.contains(parent), let from = frames[parent] else { continue }
            links.append(Link(
                child: mac, points: LinkRoute.points(from: from, to: frame, isHub: topology.isHub(mac)), health: view.status.health,
                isDimmed: filter.isDimmed(mac),
                isOld: model.known[mac]?.uplink.map { model.isStale($0.at, at: now) } ?? true,
                width: Self.width(view.rates)
            ))
        }
        let unplaced = topology.detached.filter { !hidden.contains($0) }.compactMap { frames[$0]?.origin }
        if let first = unplaced.min(by: { ($0.y, $0.x) < ($1.y, $1.x) }) {
            labels.append(Label(text: "Unplaced", origin: CGPoint(x: first.x, y: first.y - 8)))
        }
    }

    /// 1 pt up to 1 kB/s, then a point for each tenfold increase, to 6 pt at 100 MB/s.
    static func width(_ reading: RateReading) -> CGFloat {
        guard case .available(let rates, _) = reading else { return 1 }
        let busiest = max(rates.down, rates.up, 1000)
        return min(6, 1 + CGFloat(log10(busiest) - 3))
    }

    /// The topmost node at a point.
    public func node(at point: CGPoint) -> MACAddress? { nodes.last { $0.frame.contains(point) }?.mac }

    /// The closest node in a direction, for the arrow keys. With no selection, the top-left node.
    public func neighbour(of mac: MACAddress?, _ direction: Direction) -> MACAddress? {
        guard let from = nodes.first(where: { $0.mac == mac })?.frame else {
            return nodes.min { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }?.mac
        }
        var best: (cost: CGFloat, mac: MACAddress)?
        for node in nodes where node.mac != mac {
            let dx = node.frame.midX - from.midX
            let dy = node.frame.midY - from.midY
            let (ahead, aside): (CGFloat, CGFloat) = switch direction {
            case .left: (-dx, abs(dy))
            case .right: (dx, abs(dy))
            case .up: (-dy, abs(dx))
            case .down: (dy, abs(dx))
            }
            guard ahead > 6 else { continue }
            let cost = ahead + aside * 2.5
            if best.map({ cost < $0.cost }) ?? true { best = (cost, node.mac) }
        }
        return best?.mac
    }
}

/// Right-angled links that run through the gaps between nodes.
enum LinkRoute {
    static func points(from parent: CGRect, to child: CGRect, isHub: Bool) -> [CGPoint] {
        let start = CGPoint(x: parent.maxX, y: parent.midY)
        // level with the parent and to its right: one straight line
        if isHub, child.minX > parent.maxX, abs(child.midY - parent.midY) < 1 {
            return [start, CGPoint(x: child.minX, y: child.midY)]
        }
        if isHub {
            // down from the parent's left edge, below its block of clients, then across
            let x = parent.minX + 14
            let edge = child.midY > parent.midY ? parent.maxY : parent.minY
            let end = CGPoint(x: child.midX > x ? child.minX : child.maxX, y: child.midY)
            return [CGPoint(x: x, y: edge), CGPoint(x: x, y: child.midY), end]
        }
        guard child.minX > parent.maxX else {
            return [CGPoint(x: parent.midX, y: parent.midY), CGPoint(x: child.midX, y: child.midY)]
        }
        // along the gap above the client's row, then down into it
        let busX = parent.maxX + 12
        let laneY = child.minY - LayoutMetrics.clientGap.height / 2
        return [
            start, CGPoint(x: busX, y: parent.midY), CGPoint(x: busX, y: laneY),
            CGPoint(x: child.midX, y: laneY), CGPoint(x: child.midX, y: child.minY)
        ]
    }
}
