import CoreGraphics
import Foundation
@testable import NetMonCore
import Testing

@Suite("Map layout")
struct LayoutTests {
    private let topology = Synthetic.topology
    private let first = LayoutEngine.update(Synthetic.topology, previous: MapLayout(), saved: [:])

    @Test("The same inputs give the same positions, whatever order the devices came in")
    func deterministic() {
        #expect(first == LayoutEngine.update(Topology(Synthetic.nodes.reversed()), previous: MapLayout(), saved: [:]))
        #expect(first.placements.count == 97)
    }

    @Test func noOverlapAtFullSize() { #expect(overlaps(first, topology) == 0) }

    @Test("Runs left to right from the gateway")
    func leftToRight() throws {
        for (mac, parent) in topology.parents {
            let own = try #require(first.placements[mac]).origin.x
            let above = try #require(first.placements[parent]).origin.x
            #expect(own > above)
        }
    }

    @Test("A data refresh runs no layout and moves nothing")
    func refresh() {
        var model = Synthetic.model()
        let before = model.layout
        #expect(model.layoutRevision == 1)
        for time in stride(from: 4.0, through: 60, by: 4) {
            let clients = Synthetic.clientNumbers.map { clientRow($0, on: Synthetic.parent(ofClient: $0), connected: 60 + time) }
            let hubs = Synthetic.hubs.map { hubRow($0, name: "renamed-\($0)-\(Int(time))", state: $0 % 5 == 3 ? "OFFLINE" : "ONLINE") }
            model.applyOfficial(devices: RowSet(rows: hubs), clients: RowSet(rows: clients), at: at(time))
            model.applyLegacy(devices: Synthetic.legacyDevices, clients: nil, at: at(time))
            model.applyPing([hub(2): Int(time) % 8 == 0 ? 0.01 : nil], at: at(time))
            model.rebuildTopology(at: at(time))
        }
        #expect(model.layout == before)
        #expect(model.layoutRevision == 1)
    }

    @Test("Devices that leave and arrive move no one else, and newcomers take free spots")
    func comeAndGo() {
        let gone: Set<MACAddress> = [client(3), client(30), hub(20)]
        let fewer = Topology(Synthetic.nodes.filter { !gone.contains($0.mac) })
        let without = LayoutEngine.update(fewer, previous: first, saved: [:])
        #expect(without.placements.allSatisfy { first.placements[$0.key]?.origin == $0.value.origin })

        let added = (100..<140).map { Topology.Node(mac: client($0), parent: hub(1 + $0 % 5), isHub: false) }
            + [Topology.Node(mac: hub(40), parent: hub(2), isHub: true), Topology.Node(mac: client(150), parent: nil, isHub: false)]
        let more = Topology(Synthetic.nodes + added)
        let grown = LayoutEngine.update(more, previous: first, saved: [:])
        #expect(grown.placements.count == 97 + added.count)
        #expect(first.placements.allSatisfy { grown.placements[$0.key] == $0.value })
        #expect(overlaps(grown, more) == 0)
    }

    @Test("A client that moves to another access point moves beside it; nothing else does")
    func roaming() {
        let nodes = Synthetic.nodes.map { $0.mac == client(4) ? Topology.Node(mac: client(4), parent: hub(11), isHub: false) : $0 }
        let roamed = Topology(nodes)
        let layout = LayoutEngine.update(roamed, previous: first, saved: [:])
        #expect(topology.nodes.keys.filter { layout.placements[$0]?.origin != first.placements[$0]?.origin } == [client(4)])
        #expect(overlaps(layout, roamed) == 0)
    }

    @Test("Saved positions win, in an update and in Tidy, and Tidy places nothing on top of them")
    func saved() {
        let spots = [client(7): CGPoint(x: 300, y: 8), hub(5): CGPoint(x: -400, y: 900)]
        let tidied = LayoutEngine.tidy(topology, names: [:], saved: spots)
        for layout in [
            LayoutEngine.update(topology, previous: MapLayout(), saved: spots),
            LayoutEngine.update(topology, previous: first, saved: spots), tidied
        ] {
            #expect(spots.allSatisfy { layout.placements[$0.key]?.origin == $0.value })
        }
        #expect(overlaps(tidied, topology) == 0)
    }

    @Test("Dragging a hub takes its clients along, except those placed by hand")
    func dragging() throws {
        let clients = topology.clients(of: hub(3))
        let pinned = try #require(clients.first)
        let origin = try #require(first.placements[hub(3)]?.origin)
        let target = CGPoint(x: origin.x + 50, y: origin.y - 20)
        let moved = LayoutEngine.move(hub(3), to: target, in: first, topology: topology, saved: [pinned: .zero])
        #expect(moved.placements[pinned] == first.placements[pinned])
        for client in clients.dropFirst() {
            let old = try #require(first.placements[client]?.origin)
            #expect(moved.placements[client]?.origin == CGPoint(x: old.x + 50, y: old.y - 20))
        }
        #expect(moved.placements[hub(4)] == first.placements[hub(4)])
    }

    @Test("Links learned after the first map rearrange it once")
    func linksArriveLate() {
        let unlinked = Topology(Synthetic.nodes.map { node in
            node.isHub ? .init(mac: node.mac, parent: nil, isHub: true, isGateway: node.isGateway) : node
        })
        let early = LayoutEngine.update(unlinked, previous: MapLayout(), saved: [:])
        #expect(overlaps(early, unlinked) == 0)
        #expect(LayoutEngine.update(topology, previous: early, saved: [:]) == first)
    }

    @Test func layoutSurvivesSaving() throws {
        let data = try JSONEncoder().encode(first)
        #expect(try JSONDecoder().decode(MapLayout.self, from: data) == first)
    }
}

@Suite("Dashboard and map scene")
struct DashboardTests {
    private func dashboard(_ model: NetworkModel, _ filter: String = "", hubs: Set<MACAddress> = [], at now: Date = start) -> Dashboard {
        var state = ViewState()
        state.filterText = filter
        state.chosenHubs = hubs
        return Dashboard(model, state, at: now)
    }

    @Test("A filter dims the map without hiding or moving anything, and dimmed nodes keep their colour")
    func filterDims() {
        let model = Synthetic.model()
        let plain = dashboard(model)
        let filtered = dashboard(model, "on SW02")
        #expect(filtered.scene.nodes.map(\.frame) == plain.scene.nodes.map(\.frame))
        #expect(filtered.scene.nodes.map(\.health) == plain.scene.nodes.map(\.health))
        let lit = Set(filtered.scene.nodes.filter { !$0.isDimmed }.map(\.mac))
        #expect(lit == Synthetic.clients(on: 2).union([hub(0), hub(2)]))
        #expect(filtered.scene.links.count { !$0.isDimmed } == lit.count - 1)
        #expect(Set(filtered.clients.map(\.mac)) == Synthetic.clients(on: 2))
        #expect(filtered.infrastructure.isEmpty)
    }

    @Test("The Clients pane lists the clients of the chosen switches")
    func chosenHubs() {
        let chosen = dashboard(Synthetic.model(), hubs: [hub(2), hub(3)])
        #expect(Set(chosen.clients.map(\.mac)) == Synthetic.clients(on: 2, 3))
        #expect(chosen.clientsTitle == "SW02, SW03")
        #expect(dashboard(Synthetic.model()).clients.count == 73)
    }

    @Test("Hide offline hides away and down devices, keeps their place, and keeps a parent that is needed")
    func hideOffline() {
        var model = Synthetic.model()
        let hubs = Synthetic.hubs.map { hubRow($0, state: [1, 23].contains($0) ? "OFFLINE" : "ONLINE") }
        let clients = Synthetic.clientRows.rows.filter { $0.mac != client(0) }
        model.applyOfficial(devices: RowSet(rows: hubs), clients: RowSet(rows: clients), at: at(4))
        let before = dashboard(model, at: at(4))
        var settings = AppSettings()
        settings.hidesOffline = true
        model.update(settings, at: at(4))
        let after = dashboard(model, at: at(4))
        let shown = Set(after.scene.nodes.map(\.mac))
        #expect(!shown.contains(client(0)))
        #expect(!shown.contains(hub(23)))
        // SW01 is down, but online devices hang off it
        #expect(shown.contains(hub(1)))
        #expect(after.scene.bounds == before.scene.bounds)
        #expect(after.scene.nodes == before.scene.nodes.filter { shown.contains($0.mac) })
    }

    @Test("Offline clients show for the chosen number of days; one with no known link is Unplaced")
    func cutoff() {
        var model = Synthetic.model()
        func remember(_ number: Int, days: Double, parent: MACAddress?) -> RememberedClientRow {
            RememberedClientRow(
                mac: client(number), name: nil, hostname: "old-\(number)", ip: nil, isWired: true,
                lastSeen: at(-days * 86400), parent: parent, port: nil
            )
        }
        let rows = [remember(200, days: 29, parent: hub(2)), remember(201, days: 31, parent: hub(2)), remember(202, days: 1, parent: nil)]
        model.applyRemembered(RowSet(rows: rows), at: start)
        model.rebuildTopology(at: start)
        #expect(model.topology.parents[client(200)] == hub(2))
        #expect(model.topology.nodes[client(201)] == nil)
        #expect(model.topology.detached == [client(202)])
        #expect(dashboard(model).scene.labels.map(\.text) == ["Unplaced"])
        var settings = AppSettings()
        settings.offlineDays = 60
        model.update(settings, at: start)
        #expect(model.topology.nodes[client(201)] != nil)
    }

    @Test("A client marked as infrastructure moves to that list and gets a rounded box in the same place")
    func treatAsInfrastructure() throws {
        var model = Synthetic.model()
        let before = try #require(dashboard(model).scene.nodes.first { $0.mac == client(5) })
        var settings = AppSettings()
        settings[device: client(5)].isInfrastructure = true
        settings[device: client(5)].name = "Pi-hole"
        model.update(settings, at: start)
        let marked = dashboard(model)
        let after = try #require(marked.scene.nodes.first { $0.mac == client(5) })
        #expect(marked.infrastructure.last?.name == "Pi-hole")
        #expect(!before.isRounded)
        #expect(after.isRounded)
        #expect(before.frame == after.frame)
    }

    @Test func linkWidth() {
        #expect(MapScene.width(.unavailable) == 1)
        #expect(MapScene.width(.available(Rates(down: 0, up: 0), .device)) == 1)
        #expect(MapScene.width(.available(Rates(down: 10, up: 1e6), .device)) == 4)
        #expect(MapScene.width(.available(Rates(down: 1e12, up: 0), .device)) == 6)
    }

    @Test func zoomDetail() {
        #expect([0.2, 0.5, 1].map(MapScene.Detail.init(scale:)) == [.status, .names, .full])
    }

    @Test("Arrow keys move to the nearest node that way")
    func neighbours() throws {
        let scene = dashboard(Synthetic.model()).scene
        #expect(scene.neighbour(of: nil, .right) == hub(0))
        #expect(scene.neighbour(of: hub(0), .left) == nil)
        let right = try #require(scene.neighbour(of: hub(0), .right))
        let frame = try #require(scene.nodes.first { $0.mac == right }?.frame)
        #expect(scene.node(at: CGPoint(x: frame.midX, y: frame.midY)) == right)
    }

    @Test("Settings with an unreadable entry keep the rest")
    func settingsDecoding() throws {
        var settings = AppSettings()
        settings.gateway = "192.0.2.1"
        settings.hiddenPanes = [.events]
        settings[device: hub(1)].name = "Rack"
        settings.save(SavedFilter(name: "a", text: "on SW01"))
        settings.save(SavedFilter(name: "a", text: "on SW02"))
        #expect(settings.filters.map(\.text) == ["on SW02"])
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(AppSettings.self, from: data) == settings)
        let damaged = Data(#"{"gateway": "192.0.2.1", "offlineDays": "soon", "hiddenPanes": ["nothing"], "devices": 4}"#.utf8)
        let read = try JSONDecoder().decode(AppSettings.self, from: damaged)
        #expect(read.gateway == "192.0.2.1")
        #expect(read.offlineDays == 30)
    }
}
