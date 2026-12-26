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
    /// How far the search for a free spot goes to the right.
    static let mostColumns = 4
    static let unplacedColumns = 8
    static let unplacedGap: CGFloat = 90

    public static func size(isHub: Bool) -> CGSize { isHub ? hub : client }
    static var cell: CGSize { CGSize(width: client.width + clientGap.width, height: client.height + clientGap.height) }
    /// How far below its hub's top edge the first row of clients starts.
    static let inset = (hub.height - client.height) / 2
    /// The aspect ratio Tidy aims for when the window's is unknown.
    public static let aspect: CGFloat = 1.6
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
    /// - Parameters:
    ///   - names: sorts siblings by name; without one, by MAC.
    ///   - aspect: the width over height to fill.
    public static func tidy(
        _ topology: Topology, names: [MACAddress: String], saved: [MACAddress: CGPoint], aspect: CGFloat = LayoutMetrics.aspect
    ) -> MapLayout {
        let saved = saved.filter { topology.nodes[$0.key] != nil && $0.value.x.isFinite && $0.value.y.isFinite }
        let plan = TidyPlan.best(topology, names: names, saved: saved, aspect: aspect)
        var board = Board(topology)
        for (mac, point) in saved { board.place(mac, at: point) }
        // a hub that has to make way for something placed by hand takes its clients and downstream hubs along
        var shifts: [MACAddress: CGSize] = [:]
        for unit in plan.units {
            let isFixed = unit.hub.map { saved[$0] != nil } ?? false
            let shift = isFixed ? .zero : unit.hub.flatMap { topology.parents[$0] }.flatMap { shifts[$0] } ?? .zero
            let group = unit.members.filter { saved[$0] == nil }.compactMap { mac in
                plan.origins[mac].map { (mac: mac, origin: CGPoint(x: $0.x + shift.width, y: $0.y + shift.height)) }
            }
            let extra = board.place(group)
            if let hub = unit.hub, !isFixed {
                shifts[hub] = CGSize(width: shift.width + extra.width, height: shift.height + extra.height)
            }
        }
        return board.layout
    }

    /// Moves a node the user dragged, and by the same distance the others selected with it. A hub takes along the
    /// clients the user has not placed by hand.
    public static func move(
        _ mac: MACAddress, with others: Set<MACAddress> = [], to origin: CGPoint, in layout: MapLayout, topology: Topology,
        saved: [MACAddress: CGPoint]
    ) -> MapLayout {
        guard let old = layout.placements[mac]?.origin else { return layout }
        let chosen = others.union([mac])
        let moving = chosen.union(topology.clients(ofAny: chosen).filter { saved[$0] == nil })
        var layout = layout
        for item in moving {
            layout.placements[item]?.origin.x += origin.x - old.x
            layout.placements[item]?.origin.y += origin.y - old.y
        }
        layout.placements[mac]?.origin = origin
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

    /// Places nodes that belong together at the free spot closest to where they should be, searching right and both
    /// ways vertically in block steps. Returns how far that is.
    @discardableResult
    mutating func place(_ group: [(mac: MACAddress, origin: CGPoint)]) -> CGSize {
        let wanted = group.map { CGRect(origin: $0.origin, size: LayoutMetrics.size(isHub: topology.isHub($0.mac))) }
        guard let top = wanted.map(\.minY).min() else { return .zero }
        let cell = LayoutMetrics.cell
        let limit = frames.count + 2
        var best: (cost: CGFloat, offset: CGSize)?
        for column in 0...LayoutMetrics.mostColumns {
            for step in 0...(limit * 2) {
                // 0, +1, -1, +2, -2 …
                let row = step.isMultiple(of: 2) ? -(step / 2) : step / 2 + 1
                let offset = CGSize(width: CGFloat(column) * cell.width, height: CGFloat(row) * cell.height)
                let cost = offset.width + abs(offset.height) * 1.5
                if let best, best.cost <= cost { continue }
                if wanted.allSatisfy({ isFree($0.offsetBy(dx: offset.width, dy: offset.height)) }) { best = (cost, offset) }
            }
        }
        let below = CGSize(width: 0, height: (frames.map(\.maxY).max() ?? 0) + cell.height - top)
        let offset = best?.offset ?? below
        for item in group { place(item.mac, at: CGPoint(x: item.origin.x + offset.width, y: item.origin.y + offset.height)) }
        return offset
    }

    mutating func placeNearParent(_ mac: MACAddress) {
        if let parent = topology.parents[mac], let frame = layout.frame(of: parent, isHub: true) {
            let gap = LayoutMetrics.columnGap
            let block = topology.clients(of: parent).compactMap { layout.frame(of: $0, isHub: false)?.maxX }.max() ?? frame.maxX
            let x = topology.isHub(mac) ? max(frame.maxX, block) + 2 * gap : frame.maxX + gap
            place([(mac, CGPoint(x: x, y: topology.isHub(mac) ? frame.minY : frame.minY + LayoutMetrics.inset))])
            return
        }
        // join the Unplaced group where it already is, or start it below everything else
        let group = topology.detached.compactMap { layout.placements[$0]?.origin }
        let start = group.min { ($0.y, $0.x) < ($1.y, $1.x) }
        let bottom = frames.map(\.maxY).max() ?? 0
        place([(mac, start ?? CGPoint(x: frames.map(\.minX).min() ?? 0, y: bottom + LayoutMetrics.unplacedGap))])
    }

    private func isFree(_ frame: CGRect) -> Bool {
        let padded = frame.insetBy(dx: -4, dy: -4)
        return !frames.contains { $0.intersects(padded) }
    }
}

/// The ideal tree. Each hub has its clients in a block to its right, and its downstream hubs in a column to the
/// right of that block, starting level with it. Every hub's subtree has a rectangle of its own, and the link to the
/// downstream hubs runs through the empty strip above the block, so no link crosses another or passes through a node.
private struct TidyPlan {
    /// A hub with its clients: what has to stay together. Without a hub, one unplaced client.
    struct Unit {
        var hub: MACAddress?
        var members: [MACAddress]
    }

    private struct Shape {
        var clients: [MACAddress]
        var columns: Int
        var hubs: [MACAddress]
        var size: CGSize
        var childX: CGFloat
    }

    let topology: Topology
    let names: [MACAddress: String]
    /// Nodes placed by hand. A hub among them starts a tree of its own, where the user put it.
    let saved: [MACAddress: CGPoint]
    /// A block of clients has no more rows than this, unless the hubs beside it need the height anyway.
    let mostRows: Int
    /// The shape of the window: width over height.
    let aspect: CGFloat
    private(set) var origins: [MACAddress: CGPoint] = [:]
    private(set) var units: [Unit] = []
    private var shapes: [MACAddress: Shape] = [:]
    private var extent = CGSize.zero

    /// Tries blocks from flat to tall, and keeps the plan that can be shown largest in the window.
    static func best(_ topology: Topology, names: [MACAddress: String], saved: [MACAddress: CGPoint], aspect: CGFloat) -> TidyPlan {
        let most = topology.nodes.keys.map { topology.clients(of: $0).count }.max() ?? 0
        let plans = (1...max(1, most)).map { TidyPlan(topology, names: names, saved: saved, mostRows: $0, aspect: aspect) }
        // min(by:) keeps the first of equals, which is the flattest
        return plans.min { $0.shrinkage < $1.shrinkage } ?? plans[0]
    }

    private var shrinkage: CGFloat { max(extent.width / aspect, extent.height) }

    private init(_ topology: Topology, names: [MACAddress: String], saved: [MACAddress: CGPoint], mostRows: Int, aspect: CGFloat) {
        self.topology = topology
        self.names = names
        self.saved = saved
        self.mostRows = mostRows
        self.aspect = aspect
        run()
    }

    private mutating func run() {
        for hub in sorted(saved.keys.filter(topology.isHub)) {
            measure(hub)
            place(hub, at: saved[hub] ?? .zero)
        }
        // the other trees flow in rows below the gateway's, as wide as it is
        var size = CGSize.zero
        let base = topology.root.flatMap { saved[$0] } ?? .zero
        if let root = topology.root {
            measure(root)
            size = shapes[root]?.size ?? .zero
            if saved[root] == nil { place(root, at: base) }
        }
        let loose = sorted(topology.detached.filter { saved[$0] == nil })
        let widest = max(size.width, CGFloat(LayoutMetrics.unplacedColumns) * LayoutMetrics.cell.width)
        var y = size.height > 0 ? size.height + LayoutMetrics.unplacedGap : 0
        var x: CGFloat = 0
        var rowHeight: CGFloat = 0
        for (isHub, group) in [(true, loose.filter(topology.isHub)), (false, loose.filter { !topology.isHub($0) })] {
            for mac in group {
                if isHub { measure(mac) }
                let own = shapes[mac]?.size ?? LayoutMetrics.cell
                if x > 0, x + own.width > widest {
                    y += rowHeight
                    (x, rowHeight) = (0, 0)
                }
                let origin = CGPoint(x: base.x + x, y: base.y + y)
                if isHub {
                    place(mac, at: origin)
                } else {
                    origins[mac] = origin
                    units.append(Unit(hub: nil, members: [mac]))
                }
                x += own.width + (isHub ? LayoutMetrics.columnGap * 2 : 0)
                rowHeight = max(rowHeight, own.height)
                size.width = max(size.width, x)
            }
            y += rowHeight
            (x, rowHeight) = (0, 0)
        }
        extent = CGSize(width: size.width, height: loose.isEmpty ? size.height : y)
    }

    /// Works out the size of a hub's subtree, from the leaves up.
    private mutating func measure(_ hub: MACAddress) {
        guard shapes[hub] == nil else { return }
        let hubs = sorted(topology.hubs(under: hub).filter { saved[$0] == nil })
        for child in hubs { measure(child) }
        let clients = sorted(topology.clients(of: hub).filter { saved[$0] == nil })
        let below = hubs.compactMap { shapes[$0]?.size }
        let hubsHeight = below.map(\.height).reduce(0, +)
        let cell = LayoutMetrics.cell
        let spare = Int(((hubsHeight - LayoutMetrics.rowGap - LayoutMetrics.inset) / cell.height).rounded(.down))
        let rows = max(mostRows, spare)
        let columns = (clients.count + rows - 1) / rows
        let usedRows = columns == 0 ? 0 : (clients.count + columns - 1) / columns
        let height = max(LayoutMetrics.hub.height, LayoutMetrics.inset + CGFloat(usedRows) * cell.height) + LayoutMetrics.rowGap
        let width = LayoutMetrics.hub.width + (columns == 0 ? 0 : LayoutMetrics.columnGap + CGFloat(columns) * cell.width)
        let childX = width + LayoutMetrics.columnGap * 2
        shapes[hub] = Shape(
            clients: clients, columns: columns, hubs: hubs,
            size: CGSize(width: below.map { childX + $0.width }.max() ?? width, height: max(height, hubsHeight)), childX: childX
        )
    }

    private mutating func place(_ hub: MACAddress, at origin: CGPoint) {
        guard let shape = shapes[hub] else { return }
        origins[hub] = origin
        units.append(Unit(hub: hub, members: [hub] + shape.clients))
        for (index, client) in shape.clients.enumerated() {
            origins[client] = CGPoint(
                x: origin.x + LayoutMetrics.hub.width + LayoutMetrics.columnGap
                    + CGFloat(index % shape.columns) * LayoutMetrics.cell.width,
                y: origin.y + LayoutMetrics.inset + CGFloat(index / shape.columns) * LayoutMetrics.cell.height
            )
        }
        var y = origin.y
        for child in shape.hubs {
            place(child, at: CGPoint(x: origin.x + shape.childX, y: y))
            y += shapes[child]?.size.height ?? 0
        }
    }

    private func sorted(_ macs: [MACAddress]) -> [MACAddress] {
        macs.sorted { (names[$0]?.lowercased() ?? "", $0) < (names[$1]?.lowercased() ?? "", $1) }
    }
}
