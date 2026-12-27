import CoreGraphics
import Foundation

/// What the user has chosen on screen.
public struct ViewState: Equatable, Sendable {
    public var selection: MACAddress?
    /// Devices selected together, by dragging a box or with ⇧-click. Empty while a single device is selected.
    public var group: Set<MACAddress> = []
    /// The switches and access points whose clients the Clients pane lists. Empty lists every client.
    public var chosenHubs: Set<MACAddress> = []
    /// True when the user chose the hubs themselves, so the map dims everything else. False when they are only the
    /// parent of a client that was clicked.
    public var dimsOthers = false
    public var filterText = ""
    public var network = NetworkChoice.all

    public init() {}
}

/// The whole interface as data: the lists, the Info rows and the map scene.
public struct Dashboard: Equatable, Sendable {
    public var networks: [NetworkEntry] = []
    /// The network in use: All when the chosen one no longer has any devices.
    public var network = NetworkChoice.all
    public var infrastructure: [DeviceView] = []
    public var clients: [DeviceView] = []
    public var clientsTitle = ""
    public var selected: DeviceView?
    public var info: [InfoRow] = []
    /// What the typed filter and the chosen network leave.
    public var filter: FilterResult = .inactive
    public var hasTypedFilter = false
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
        hasTypedFilter = filter.isActive

        let hidden = model.settings.hidesOffline ? Self.hidden(views, topology) : []
        let members = model.networks(of: views.keys)
        networks = NetworkEntry.list(members, shown: Set(views.keys).subtracting(hidden))
        if state.network != .all, networks.contains(where: { $0.choice == state.network }) {
            network = state.network
            filter = filter.limited(to: members[network, default: []], in: topology)
        }

        let shown = views.values.filter { !hidden.contains($0.mac) }
        let listed = shown.filter { !filter.isActive || filter.matches.contains($0.mac) }
        // a network's list also has the switches and access points that carry it, so that they can be chosen
        infrastructure = (filter.isActive && !hasTypedFilter ? shown.filter { filter.lit.contains($0.mac) } : listed)
            .filter(\.isInfrastructure).sorted(by: Self.infrastructureOrder)
        let chosen = state.chosenHubs.filter(topology.isHub)
        let showsAll = hasTypedFilter || chosen.isEmpty
        let reach = model.settings.hubReach == .downstream ? topology.withDownstreamHubs(chosen) : chosen
        let attached = topology.clients(ofAny: reach)
        clients = listed.filter { !$0.role.isHub && (showsAll || attached.contains($0.mac)) }.sorted(by: Self.clientOrder)
        let chosenNames = chosen.map(model.name).sorted().joined(separator: ", ") + (reach == chosen ? "" : " and below")
        let scope = hasTypedFilter ? "matching" : chosen.isEmpty ? nil : chosenNames
        let parts = [network == .all ? nil : network.title, scope].compactMap(\.self)
        clientsTitle = parts.isEmpty ? "all" : parts.joined(separator: ", ")

        if let selection = state.selection {
            selected = views[selection]
            if selected != nil { info = model.info(selection, at: now) }
        }
        var lit = filter.isActive ? filter.lit : nil
        var matches = filter.isActive ? filter.matches : []
        if !hasTypedFilter, state.dimsOthers, !chosen.isEmpty {
            let around = reach.union(reach.flatMap { topology.children[$0] ?? [] })
            lit = lit.map { around.intersection($0).union(chosen) } ?? around
            matches.formIntersection(around)
        }
        let marks = MapScene.Marks(
            lit: lit, matches: matches, hidden: hidden,
            selected: state.group.union(state.selection.map { [$0] } ?? [])
        )
        scene = MapScene(model, views, marks, at: now)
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
