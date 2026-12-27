import Foundation

/// Which network's devices to show.
public enum NetworkChoice: Hashable, Sendable {
    case all
    case named(String)
    /// Clients whose network UniFi hasn't given.
    case unknown

    public var title: String {
        switch self {
        case .all: "All"
        case .named(let name): name
        case .unknown: "Unknown"
        }
    }
}

/// One row of the Networks pane.
public struct NetworkEntry: Equatable, Sendable, Identifiable {
    public var choice: NetworkChoice
    /// How many of its devices are shown.
    public var count: Int
    public var id: NetworkChoice { choice }
}

extension NetworkModel {
    /// The networks of these devices. The gateway is on every network, so it belongs to none.
    func networks(of macs: some Sequence<MACAddress>) -> [NetworkChoice: Set<MACAddress>] {
        var members: [NetworkChoice: Set<MACAddress>] = [:]
        for mac in macs {
            guard let device = known[mac], device.role != .gateway else { continue }
            if let name = device.network {
                members[.named(name), default: []].insert(mac)
            } else if !device.role.isHub {
                members[.unknown, default: []].insert(mac)
            }
        }
        return members
    }
}

extension NetworkEntry {
    /// All first, then by name, then Unknown.
    static func list(_ members: [NetworkChoice: Set<MACAddress>], shown: Set<MACAddress>) -> [NetworkEntry] {
        let named = members.keys.filter { $0 != .unknown }.sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.title < $1.title : order == .orderedAscending
        }
        // when no network is known at all, "Unknown" would only repeat "All"
        let choices = named + (named.isEmpty || members[.unknown] == nil ? [] : [.unknown])
        return [NetworkEntry(choice: .all, count: shown.count)]
            + choices.map { NetworkEntry(choice: $0, count: members[$0, default: []].intersection(shown).count) }
    }
}

extension Topology {
    /// These devices and everything between them and the gateway.
    func withPaths(to macs: Set<MACAddress>) -> Set<MACAddress> {
        macs.reduce(into: macs) { $0.formUnion(path(to: $1)?.nodes ?? []) }
    }
}

extension FilterResult {
    /// Keeps only the matches in `members`, or matches all of them when no filter was typed.
    func limited(to members: Set<MACAddress>, in topology: Topology) -> FilterResult {
        let kept = isActive ? matches.intersection(members) : members
        return FilterResult(
            isActive: true, matches: kept, lit: topology.withPaths(to: kept),
            message: message ?? (kept.isEmpty ? "No matches" : nil)
        )
    }
}
