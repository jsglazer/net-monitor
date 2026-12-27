import Foundation
@testable import NetMonCore

/// A fixed start time: no test reads the real clock.
let start = Date(timeIntervalSince1970: 1_766_664_000)

func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

/// Invented MACs, all starting 02:00:00.
func mac(_ kind: Int, _ number: Int) -> MACAddress {
    let digits = [2, 0, 0, kind, number / 256, number % 256].map { byte in
        let hex = String(byte, radix: 16)
        return hex.count == 1 ? "0" + hex : hex
    }.joined()
    guard let mac = MACAddress(digits) else { fatalError("bad test MAC \(digits)") }
    return mac
}

func hub(_ number: Int) -> MACAddress { mac(1, number) }
func client(_ number: Int) -> MACAddress { mac(2, number) }

func hubRow(_ number: Int, name: String? = nil, state: String? = "ONLINE") -> OfficialDeviceRow {
    OfficialDeviceRow(
        mac: hub(number), id: "hub-\(number)", name: name ?? Synthetic.hubName(number), ip: "192.0.2.\(number + 1)",
        model: number == 0 ? "UDM Pro" : "USW Flex", state: state, features: ["switching"]
    )
}

func clientRow(_ number: Int, on parent: Int = 1, ip: String? = nil, connected: Double = 3600) -> OfficialClientRow {
    OfficialClientRow(
        mac: client(number), name: "client-\(number)", ip: ip ?? "198.51.100.\(number + 1)",
        connectedAt: start.addingTimeInterval(-connected), uplinkDeviceID: "hub-\(parent)"
    )
}

func legacyHub(_ number: Int, parent: Int?, ports: [LegacyPort] = []) -> LegacyDeviceRow {
    LegacyDeviceRow(
        mac: hub(number), type: number == 0 ? "udm" : "usw", name: nil, model: nil, uptime: 90000,
        uplink: LegacyUplink(mac: parent.map(hub), remotePort: number, isWireless: false, rates: nil), ports: ports, network: "LAN"
    )
}

func legacyClient(_ number: Int, port: Int, rates: Rates? = nil, network: String? = nil) -> LegacyClientRow {
    LegacyClientRow(
        mac: client(number), name: nil, hostname: "client-\(number).local", isWired: true, parent: hub(1),
        port: port, connectedFor: 3600, rates: rates, network: network
    )
}

/// 24 infrastructure devices and 73 clients: the gateway, four switches on it, and the rest in tiers.
enum Synthetic {
    static let hubs = 0..<24
    static let clientNumbers = 0..<73

    static func hubName(_ number: Int) -> String { number == 0 ? "Gateway" : "SW\(number < 10 ? "0" : "")\(number)" }
    static func parent(ofHub number: Int) -> Int? { number == 0 ? nil : number <= 4 ? 0 : 1 + (number - 5) % 8 }
    static func parent(ofClient number: Int) -> Int { 1 + (number * 5 + number / 7) % 13 }
    static func clients(on hubs: Int...) -> Set<MACAddress> {
        Set(clientNumbers.filter { hubs.contains(parent(ofClient: $0)) }.map(client))
    }

    static var nodes: [Topology.Node] {
        hubs.map { number in
            Topology.Node(mac: hub(number), parent: parent(ofHub: number).map(hub), isHub: true, isGateway: number == 0)
        } + clientNumbers.map { Topology.Node(mac: client($0), parent: hub(parent(ofClient: $0)), isHub: false) }
    }

    static var topology: Topology { Topology(nodes) }
    static var devices: RowSet<OfficialDeviceRow> { RowSet(rows: hubs.map { hubRow($0) }) }
    static var clientRows: RowSet<OfficialClientRow> { RowSet(rows: clientNumbers.map { clientRow($0, on: parent(ofClient: $0)) }) }
    static var legacyDevices: RowSet<LegacyDeviceRow> { RowSet(rows: hubs.map { legacyHub($0, parent: parent(ofHub: $0)) }) }

    static func model() -> NetworkModel {
        var model = NetworkModel()
        model.applyOfficial(devices: devices, clients: clientRows, at: start)
        model.applyLegacy(devices: legacyDevices, clients: nil, at: start)
        model.rebuildTopology(at: start)
        return model
    }
}

/// How many pairs of nodes overlap.
func overlaps(_ layout: MapLayout, _ topology: Topology) -> Int {
    let frames = topology.nodes.keys.sorted().compactMap { layout.frame(of: $0, isHub: topology.isHub($0)) }
    return frames.indices.reduce(0) { total, index in
        total + frames[(index + 1)...].count { $0.intersects(frames[index]) }
    }
}

func bounds(_ layout: MapLayout, _ topology: Topology) -> CGRect {
    topology.nodes.keys.compactMap { layout.frame(of: $0, isHub: topology.isHub($0)) }.reduce(.null) { $0.union($1) }
}

/// Every place where a link passes through a node or crosses the links of another parent.
func tangles(_ layout: MapLayout, _ topology: Topology, skipping: Set<MACAddress> = []) -> [String] {
    struct Piece {
        var child: MACAddress
        var parent: MACAddress
        var box: CGRect
    }
    var pieces: [Piece] = []
    for (child, parent) in topology.parents where !skipping.contains(child) {
        guard let from = layout.frame(of: parent, isHub: true),
              let to = layout.frame(of: child, isHub: topology.isHub(child)) else { continue }
        let points = topology.isHub(child)
            ? LinkRoute.toHub(from: from, to: to, passesClients: !topology.clients(of: parent).isEmpty)
            : LinkRoute.toClient(from: from, to: to)
        for (start, end) in zip(points, points.dropFirst()) {
            pieces.append(Piece(child: child, parent: parent, box: CGRect(
                x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y)
            )))
        }
    }
    func meet(_ left: CGRect, _ right: CGRect) -> Bool {
        left.minX <= right.maxX && right.minX <= left.maxX && left.minY <= right.maxY && right.minY <= left.maxY
    }
    var found: [String] = []
    for (index, piece) in pieces.enumerated() {
        for mac in topology.nodes.keys where mac != piece.child && mac != piece.parent {
            guard let frame = layout.frame(of: mac, isHub: topology.isHub(mac)) else { continue }
            if meet(piece.box, frame) { found.append("\(piece.parent) to \(piece.child) passes through \(mac)") }
        }
        for other in pieces[(index + 1)...] where other.parent != piece.parent && meet(piece.box, other.box) {
            // a link into a hub and the links out of it meet at the hub itself
            if other.parent != piece.child, piece.parent != other.child {
                found.append("\(piece.parent) to \(piece.child) crosses \(other.parent) to \(other.child)")
            }
        }
    }
    return found
}
