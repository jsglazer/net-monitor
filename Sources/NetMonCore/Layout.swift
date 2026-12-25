import CoreGraphics
import Foundation

/// Where every node sits. Saved between launches so the map keeps its shape.
public struct MapLayout: Codable, Equatable, Sendable {
    public struct Placement: Codable, Equatable, Sendable {
        /// The node's top-left corner.
        public var origin: CGPoint
        /// The parent it was placed beside, to notice when a client moves to another switch or AP.
        public var parent: MACAddress?
    }

    public var placements: [MACAddress: Placement]

    public init(placements: [MACAddress: Placement] = [:]) { self.placements = placements }

    public func frame(of mac: MACAddress, isHub: Bool) -> CGRect? {
        placements[mac].map { CGRect(origin: $0.origin, size: LayoutMetrics.size(isHub: isHub)) }
    }
}

public enum LayoutMetrics {
    public static let hub = CGSize(width: 150, height: 46)
    public static let client = CGSize(width: 124, height: 40)
    /// Between a hub and the clients or hubs to its right.
    static let columnGap: CGFloat = 28
    /// Between clients in a block. Links run through these gaps.
    static let clientGap = CGSize(width: 12, height: 14)
    static let rowGap: CGFloat = 26
    static let mostColumns = 4
    static let unplacedColumns = 8
    static let unplacedGap: CGFloat = 90

    public static func size(isHub: Bool) -> CGSize { isHub ? hub : client }
    static var cell: CGSize { CGSize(width: client.width + clientGap.width, height: client.height + clientGap.height) }

    /// Blocks grow wider as they grow taller.
    static func columns(_ count: Int) -> Int { min(mostColumns, max(1, Int((Double(count) / 2).squareRoot().rounded(.up)))) }
}

/// A pure function from topology, previous positions and saved positions to new positions (D11).
public enum LayoutEngine {
    /// Keeps every node where it is and finds free spots for new ones.
    public static func update(_ topology: Topology, previous: MapLayout, saved: [MACAddress: CGPoint]) -> MapLayout {
        let old = previous.placements.filter { topology.nodes[$0.key] != nil }
        // nothing worth keeping: a first run, or a map drawn before any link between hubs was known
        let hadHubLinks = old.contains { topology.isHub($0.key) && $0.value.parent != nil }
        let hasHubLinks = topology.parents.keys.contains(where: topology.isHub)
        if old.isEmpty || (!hadHubLinks && hasHubLinks) { return tidy(topology, names: [:], saved: saved) }

        var board = Board(topology)
        for (mac, point) in saved { board.place(mac, at: point) }
        var arrivals: [MACAddress] = []
        for mac in topology.nodes.keys.sorted() where board.layout.placements[mac] == nil {
            guard let placement = old[mac] else {
                arrivals.append(mac)
                continue
            }
            let parent = topology.parents[mac]
            // a client that now hangs off another switch or AP moves beside it; everything else stays
            if !topology.isHub(mac), let parent, parent != placement.parent {
                arrivals.append(mac)
            } else {
                board.place(mac, at: placement.origin)
            }
        }
        for mac in placingOrder(arrivals, topology) { board.placeNearParent(mac) }
        return board.layout
    }

    /// Rearranges everything except the nodes the user placed by hand.
    ///
    /// - Parameter names: sorts siblings by name; without one, by MAC.
    public static func tidy(_ topology: Topology, names: [MACAddress: String], saved: [MACAddress: CGPoint]) -> MapLayout {
        var ideal = TidyPlan(topology, names: names)
        ideal.run()
        var board = Board(topology)
        for (mac, point) in saved { board.place(mac, at: point) }
        for mac in placingOrder(Array(ideal.origins.keys), topology) where board.layout.placements[mac] == nil {
            guard let origin = ideal.origins[mac] else { continue }
            board.place(mac, nearest: origin)
        }
        return board.layout
    }

    /// Moves a node the user dragged. A hub takes along the clients the user has not placed by hand.
    public static func move(
        _ mac: MACAddress, to origin: CGPoint, in layout: MapLayout, topology: Topology, saved: [MACAddress: CGPoint]
    ) -> MapLayout {
        guard let old = layout.placements[mac]?.origin else { return layout }
        var layout = layout
        layout.placements[mac]?.origin = origin
        for client in topology.clients(of: mac) where saved[client] == nil {
            layout.placements[client]?.origin.x += origin.x - old.x
            layout.placements[client]?.origin.y += origin.y - old.y
        }
        return layout
    }

    /// Hubs from the gateway outwards, then clients, so a parent is placed before its children.
    private static func placingOrder(_ macs: [MACAddress], _ topology: Topology) -> [MACAddress] {
        let keyed = macs.map { mac in
            (mac: mac, rank: topology.isHub(mac) ? 0 : 1, depth: topology.path(to: mac)?.nodes.count ?? 0)
        }
        return keyed.sorted { ($0.rank, $0.depth, $0.mac) < ($1.rank, $1.depth, $1.mac) }.map(\.mac)
    }
}

/// The positions taken so far.
private struct Board {
    let topology: Topology
    private(set) var layout = MapLayout()
    private var frames: [CGRect] = []

    init(_ topology: Topology) { self.topology = topology }

    mutating func place(_ mac: MACAddress, at origin: CGPoint) {
        guard topology.nodes[mac] != nil, origin.x.isFinite, origin.y.isFinite else { return }
        layout.placements[mac] = MapLayout.Placement(origin: origin, parent: topology.parents[mac])
        frames.append(CGRect(origin: origin, size: LayoutMetrics.size(isHub: topology.isHub(mac))))
    }

    /// The free spot closest to `target`, searching right and both ways vertically in block steps.
    mutating func place(_ mac: MACAddress, nearest target: CGPoint) {
        let size = LayoutMetrics.size(isHub: topology.isHub(mac))
        let cell = LayoutMetrics.cell
        let limit = frames.count + 2
        var best: (cost: CGFloat, origin: CGPoint)?
        for column in 0...LayoutMetrics.mostColumns {
            for step in 0...(limit * 2) {
                // 0, +1, -1, +2, -2 …
                let row = step.isMultiple(of: 2) ? -(step / 2) : step / 2 + 1
                let offset = CGPoint(x: CGFloat(column) * cell.width, y: CGFloat(row) * cell.height)
                let cost = offset.x + abs(offset.y) * 1.5
                if let best, best.cost <= cost { continue }
                let origin = CGPoint(x: target.x + offset.x, y: target.y + offset.y)
                if isFree(CGRect(origin: origin, size: size)) { best = (cost, origin) }
            }
        }
        let below = CGPoint(x: target.x, y: (frames.map(\.maxY).max() ?? 0) + cell.height)
        place(mac, at: best?.origin ?? below)
    }

    mutating func placeNearParent(_ mac: MACAddress) {
        if let parent = topology.parents[mac], let frame = layout.frame(of: parent, isHub: true) {
            let gap = LayoutMetrics.columnGap
            let clientZone = CGFloat(LayoutMetrics.mostColumns) * LayoutMetrics.cell.width
            let x = topology.isHub(mac) ? frame.maxX + clientZone + 2 * gap : frame.maxX + gap
            place(mac, nearest: CGPoint(x: x, y: topology.isHub(mac) ? frame.minY : frame.midY - LayoutMetrics.client.height / 2))
            return
        }
        // join the Unplaced group where it already is, or start it below everything else
        let group = topology.detached.compactMap { layout.placements[$0]?.origin }
        let start = group.min { ($0.y, $0.x) < ($1.y, $1.x) }
        let bottom = frames.map(\.maxY).max() ?? 0
        place(mac, nearest: start ?? CGPoint(x: frames.map(\.minX).min() ?? 0, y: bottom + LayoutMetrics.unplacedGap))
    }

    private func isFree(_ frame: CGRect) -> Bool {
        let padded = frame.insetBy(dx: -4, dy: -4)
        return !frames.contains { $0.intersects(padded) }
    }
}

/// The ideal tree: hubs in columns by distance from the gateway, each with its clients in a block
/// to its right and its downstream hubs below that block, so no link crosses a block.
private struct TidyPlan {
    let topology: Topology
    let names: [MACAddress: String]
    private(set) var origins: [MACAddress: CGPoint] = [:]
    private var columnX: [CGFloat] = []

    init(_ topology: Topology, names: [MACAddress: String]) {
        self.topology = topology
        self.names = names
    }

    mutating func run() {
        let looseHubs = sorted(topology.detached.filter(topology.isHub))
        let roots = (topology.root.map { [$0] } ?? []) + looseHubs
        measureColumns(roots)
        var y: CGFloat = 0
        for hub in roots {
            y += place(hub, depth: 0, top: y)
            if hub == topology.root { y += LayoutMetrics.unplacedGap }
        }
        for (index, client) in sorted(topology.detached.filter { !topology.isHub($0) }).enumerated() {
            let column = index % LayoutMetrics.unplacedColumns
            let row = index / LayoutMetrics.unplacedColumns
            origins[client] = CGPoint(x: CGFloat(column) * LayoutMetrics.cell.width, y: y + CGFloat(row) * LayoutMetrics.cell.height)
        }
    }

    private mutating func measureColumns(_ roots: [MACAddress]) {
        var x: CGFloat = 0
        var level = roots
        while !level.isEmpty {
            columnX.append(x)
            let widest = level.map { topology.clients(of: $0).count }.max() ?? 0
            let block = widest == 0 ? 0 : CGFloat(LayoutMetrics.columns(widest)) * LayoutMetrics.cell.width + LayoutMetrics.columnGap
            x += LayoutMetrics.hub.width + block + LayoutMetrics.columnGap * 2
            level = level.flatMap(topology.hubs(under:))
        }
    }

    /// Places a hub and everything under it, and returns the height used.
    private mutating func place(_ hub: MACAddress, depth: Int, top: CGFloat) -> CGFloat {
        let x = columnX[depth]
        origins[hub] = CGPoint(x: x, y: top)
        let clients = sorted(topology.clients(of: hub))
        let columns = LayoutMetrics.columns(clients.count)
        let inset = (LayoutMetrics.hub.height - LayoutMetrics.client.height) / 2
        for (index, client) in clients.enumerated() {
            origins[client] = CGPoint(
                x: x + LayoutMetrics.hub.width + LayoutMetrics.columnGap + CGFloat(index % columns) * LayoutMetrics.cell.width,
                y: top + inset + CGFloat(index / columns) * LayoutMetrics.cell.height
            )
        }
        let rows = (clients.count + columns - 1) / columns
        let ownHeight = max(LayoutMetrics.hub.height, inset + CGFloat(rows) * LayoutMetrics.cell.height) + LayoutMetrics.rowGap
        // with no clients in the way, the first downstream hub sits level with this one
        var used = clients.isEmpty ? 0 : ownHeight
        for child in sorted(topology.hubs(under: hub)) { used += place(child, depth: depth + 1, top: top + used) }
        return max(used, ownHeight)
    }

    private func sorted(_ macs: [MACAddress]) -> [MACAddress] {
        macs.sorted { (names[$0]?.lowercased() ?? "", $0) < (names[$1]?.lowercased() ?? "", $1) }
    }
}
