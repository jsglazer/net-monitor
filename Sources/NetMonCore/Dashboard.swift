import CoreGraphics
import Foundation

/// What the user has chosen on screen.
public struct ViewState: Equatable, Sendable {
    public var selection: MACAddress?
    /// The switches and access points whose clients the Clients pane lists. Empty lists every client.
    public var chosenHubs: Set<MACAddress> = []
    public var filterText = ""

    public init() {}
}

/// The whole interface as data: the lists, the Info rows and the map scene.
public struct Dashboard: Equatable, Sendable {
    public var infrastructure: [DeviceView] = []
    public var clients: [DeviceView] = []
    public var clientsTitle = ""
    public var selected: DeviceView?
    public var info: [InfoRow] = []
    public var filter: FilterResult = .inactive
    public var scene = MapScene()

    public init() {}

    public init(_ model: NetworkModel, _ state: ViewState, at now: Date) {
        let topology = model.topology
        let occupancy = model.portOccupancy()
        var views: [MACAddress: DeviceView] = [:]
        for mac in topology.nodes.keys { views[mac] = model.view(mac, occupancy: occupancy, at: now) }

        let subjects = views.values.map { view in
            let device = model.known[view.mac]
            let names = [view.name, device?.name, device?.hostname].compactMap(\.self)
            return FilterSubject(mac: view.mac, names: names, ip: view.ip, uptime: view.uptime?.seconds)
        }
        filter = Filter(state.filterText).evaluate(subjects, in: topology)

        let hidden = model.settings.hidesOffline ? Self.hidden(views, topology) : []
        let listed = views.values.filter { !hidden.contains($0.mac) && (!filter.isActive || filter.matches.contains($0.mac)) }
        infrastructure = listed.filter(\.isInfrastructure).sorted(by: Self.infrastructureOrder)
        let chosen = state.chosenHubs.filter(topology.isHub)
        let showsAll = filter.isActive || chosen.isEmpty
        let attached = topology.clients(ofAny: chosen)
        clients = listed.filter { !$0.role.isHub && (showsAll || attached.contains($0.mac)) }.sorted(by: Self.clientOrder)
        clientsTitle = filter.isActive ? "matching" : chosen.isEmpty ? "all" : chosen.map(model.name).sorted().joined(separator: ", ")

        if let selection = state.selection {
            selected = views[selection]
            if selected != nil { info = model.info(selection, at: now) }
        }
        scene = MapScene(model, views, filter: filter, hidden: hidden, selection: state.selection, at: now)
    }

    /// Offline devices, except those with something visible attached.
    private static func hidden(_ views: [MACAddress: DeviceView], _ topology: Topology) -> Set<MACAddress> {
        var hidden = Set(views.values.filter { $0.status.health == .down || $0.status.health == .away }.map(\.mac))
        for mac in views.keys where !hidden.contains(mac) { hidden.subtract(topology.path(to: mac)?.nodes ?? []) }
        return hidden
    }

    private static func infrastructureOrder(_ left: DeviceView, _ right: DeviceView) -> Bool {
        func rank(_ view: DeviceView) -> Int {
            switch view.role {
            case .gateway: 0
            case .networkSwitch: 1
            case .accessPoint: 2
            case .client: 3
            }
        }
        return (rank(left), left.name.lowercased(), left.mac) < (rank(right), right.name.lowercased(), right.mac)
    }

    /// Connected clients first, then by address.
    private static func clientOrder(_ left: DeviceView, _ right: DeviceView) -> Bool {
        func rank(_ view: DeviceView) -> Int { view.status.health == .up || view.status.health == .disagree ? 0 : 1 }
        return (rank(left), IPv4.sortKey(left.ip), left.mac) < (rank(right), IPv4.sortKey(right.ip), right.mac)
    }
}
