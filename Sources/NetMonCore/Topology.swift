import Foundation

/// Who is attached to whom. It holds only structure, so a data refresh leaves it equal.
public struct Topology: Equatable, Sendable {
    public struct Node: Equatable, Sendable {
        public let mac: MACAddress
        public let parent: MACAddress?
        public let isHub: Bool
        public let isGateway: Bool

        public init(mac: MACAddress, parent: MACAddress?, isHub: Bool, isGateway: Bool = false) {
            self.mac = mac
            self.parent = parent
            self.isHub = isHub
            self.isGateway = isGateway
        }
    }

    public struct Path: Equatable, Sendable {
        /// From the gateway (or the highest known device) down to the device itself.
        public let nodes: [MACAddress]
        public let reachesGateway: Bool
    }

    public let nodes: [MACAddress: Node]
    public let root: MACAddress?
    /// The usable parent of each node: known, a hub, and not part of a cycle.
    public let parents: [MACAddress: MACAddress]
    /// Children of each hub, sorted by MAC.
    public let children: [MACAddress: [MACAddress]]
    /// Devices with no usable parent, other than the gateway, sorted by MAC.
    public let detached: [MACAddress]

    public init(_ list: [Node]) {
        let nodes = Dictionary(list.map { ($0.mac, $0) }, uniquingKeysWith: { first, _ in first })
        self.nodes = nodes
        let sorted = nodes.keys.sorted()
        let root = sorted.first { nodes[$0]?.isGateway == true }
        self.root = root

        var parents: [MACAddress: MACAddress] = [:]
        for mac in sorted where mac != root {
            guard let parent = nodes[mac]?.parent, parent != mac, nodes[parent]?.isHub == true else { continue }
            parents[mac] = parent
        }
        // break each cycle at its lowest MAC, so the same bad data always gives the same tree
        for start in sorted {
            var seen: Set<MACAddress> = [start]
            var current = start
            while let next = parents[current] {
                if next == start {
                    parents[start] = nil
                    break
                }
                if !seen.insert(next).inserted { break }
                current = next
            }
        }
        self.parents = parents
        children = Dictionary(grouping: sorted.filter { parents[$0] != nil }, by: { parents[$0] ?? $0 })
        detached = sorted.filter { $0 != root && parents[$0] == nil }
    }

    public func isHub(_ mac: MACAddress) -> Bool { nodes[mac]?.isHub == true }

    /// Clients attached directly to a hub.
    public func clients(of hub: MACAddress) -> [MACAddress] { (children[hub] ?? []).filter { !isHub($0) } }

    /// Clients attached directly to any of the chosen hubs.
    public func clients(ofAny hubs: Set<MACAddress>) -> Set<MACAddress> {
        hubs.reduce(into: []) { $0.formUnion(clients(of: $1)) }
    }

    public func hubs(under hub: MACAddress) -> [MACAddress] { (children[hub] ?? []).filter(isHub) }

    /// The chosen hubs and every hub downstream of them.
    public func withDownstreamHubs(_ hubs: Set<MACAddress>) -> Set<MACAddress> {
        var found = hubs
        var next = Array(hubs)
        while let hub = next.popLast() { next += self.hubs(under: hub).filter { found.insert($0).inserted } }
        return found
    }

    public func path(to mac: MACAddress) -> Path? {
        guard nodes[mac] != nil else { return nil }
        var path = [mac]
        // parents has no cycles, so this ends
        while let last = path.last, let parent = parents[last] { path.append(parent) }
        return Path(nodes: path.reversed(), reachesGateway: path.last == root)
    }

    /// True when a device sits in the Unplaced group: it has no route to the gateway.
    public func isUnplaced(_ mac: MACAddress) -> Bool { path(to: mac)?.reachesGateway != true }
}
