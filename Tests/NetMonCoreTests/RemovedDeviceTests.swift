import Foundation
@testable import NetMonCore
import Testing

@Suite("Replaced and removed devices")
struct RemovedDeviceTests {
    private let oldGateway = hubRow(0)
    /// It has a higher MAC than the one it replaces.
    private var newGateway: OfficialDeviceRow {
        var row = hubRow(9, name: "New gateway")
        row.model = "UDM Pro"
        row.ip = "203.0.113.9" // its internet side
        return row
    }

    private func model(gatewayAddress: String? = nil) -> NetworkModel {
        var settings = AppSettings()
        settings.gateway = gatewayAddress
        var model = NetworkModel(settings: settings)
        poll(&model, [oldGateway, hubRow(1)], parent: 0, at: 0)
        return model
    }

    private func poll(_ model: inout NetworkModel, _ hubs: [OfficialDeviceRow], parent: Int, total: Int? = nil, at time: Double) {
        model.applyOfficial(devices: RowSet(rows: hubs, totalCount: total), clients: RowSet(rows: [clientRow(1)]), at: at(time))
        model.applyLegacy(devices: RowSet(rows: [legacyHub(1, parent: parent)]), clients: nil, at: at(time))
        model.rebuildTopology(at: at(time))
    }

    @Test("A replaced gateway gives up the root and the address in Settings")
    func replacedGateway() {
        var model = model(gatewayAddress: "192.0.2.77")
        #expect(model.topology.root == hub(0))
        poll(&model, [newGateway, hubRow(1)], parent: 9, at: 4)
        #expect(model.topology.root == hub(9))
        #expect(!model.topology.isUnplaced(client(1)))
        #expect(model.ip(hub(9)) == "192.0.2.77")
        #expect(model.ip(hub(0)) == "192.0.2.1")
    }

    @Test("An outage does not change the root")
    func rootSurvivesOutage() {
        var model = model()
        poll(&model, [newGateway, hubRow(1)], parent: 9, at: 4)
        var offline = newGateway
        offline.state = "OFFLINE"
        poll(&model, [offline, hubRow(1)], parent: 9, at: 8)
        #expect(model.topology.root == hub(9))
    }

    @Test("Only infrastructure UniFi no longer lists can be forgotten, and it stays forgotten")
    func forget() {
        var model = model()
        model.move(hub(1), to: CGPoint(x: 5, y: 5))
        poll(&model, [oldGateway, hubRow(1, state: "OFFLINE")], parent: 0, at: 4)
        #expect(!model.canForget(hub(1))) // off, but still UniFi's
        poll(&model, [oldGateway], parent: 0, total: 2, at: 8)
        #expect(!model.canForget(hub(1))) // the list was incomplete
        poll(&model, [oldGateway], parent: 0, at: 12)
        #expect(model.canForget(hub(1)))
        #expect(!model.canForget(client(1)))
        #expect(!model.canForget(hub(0)))

        model.forget(hub(0), at: at(12))
        #expect(model.known[hub(0)] != nil)
        let events = model.log.entries.count
        model.forget(hub(1), at: at(12))
        #expect(model.topology.nodes[hub(1)] == nil)
        #expect(model.settings.devices.isEmpty)
        poll(&model, [oldGateway], parent: 0, at: 16)
        #expect(model.known[hub(1)] == nil)
        #expect(model.log.entries.count == events)
    }

    @Test("One that UniFi lists again can't be forgotten")
    func listedAgain() {
        var model = model()
        poll(&model, [oldGateway], parent: 0, at: 4)
        poll(&model, [oldGateway, hubRow(1)], parent: 0, at: 8)
        #expect(!model.canForget(hub(1)))
    }

    @Test("An offline device isn't pinged at an address that an online one now has")
    func reusedAddress() {
        var model = model()
        let hubs = RowSet(rows: [oldGateway, hubRow(1)])
        let address = "198.51.100.50"
        func health() -> Health? { model.view(client(1), at: at(20))?.status.health }
        model.applyOfficial(devices: hubs, clients: RowSet(rows: [clientRow(1, ip: address)]), at: at(4))
        model.applyOfficial(devices: hubs, clients: RowSet(rows: []), at: at(8))
        #expect(model.pingTargets(selected: client(1)).contains { $0.mac == client(1) })
        // a reply arrives, then UniFi says who the address belongs to now
        model.applyPing([client(1): 0.002], at: at(12))
        #expect(health() == .disagree)
        model.applyOfficial(devices: hubs, clients: RowSet(rows: [clientRow(2, ip: address)]), at: at(16))
        #expect(health() == .away)
        let targets = model.pingTargets(selected: client(1)).map(\.mac)
        #expect(!targets.contains(client(1)))
        #expect(targets.contains(client(2)))
    }

    @Test("An offline switch's link is as old as its last sighting")
    func offlineLink() {
        var model = model()
        let offline = [oldGateway, hubRow(1, state: "OFFLINE")]
        poll(&model, offline, parent: 0, at: 4)
        poll(&model, offline, parent: 0, at: 600)
        #expect(model.known[hub(1)]?.uplink?.at == start)
        #expect(model.info(hub(1), at: at(600)).first { $0.label == "Attached to" }?.note == "last known, 10 min ago")
        poll(&model, [oldGateway, hubRow(1)], parent: 0, at: 604)
        #expect(model.known[hub(1)]?.uplink?.at == at(604))
    }

    @Test("Nothing counts as changed within a second")
    func quietDashboard() {
        let model = model()
        let state = ViewState()
        #expect(Dashboard(model, state, at: at(1.1)) == Dashboard(model, state, at: at(1.6)))
        #expect(Dashboard(model, state, at: at(1.1)) != Dashboard(model, state, at: at(2.1)))
    }

    @Test("One unreadable entry in the settings loses only itself, and the loss is noticed")
    func damagedEntries() throws {
        let damaged = Data("""
        {"gateway": "192.0.2.1", "hiddenPanes": ["events", "nothing"], "filters": [{"name": "a", "text": "b"}, {"name": "c"}],
         "devices": {"02:00:00:01:00:01": {"name": "Attic", "position": [1, 2.5]}, "02:00:00:01:00:02": {"name": 5, "position": [3, 4]},
                     "nonsense": {"name": "x"}}}
        """.utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: damaged)
        #expect(settings.hiddenPanes == [.events])
        #expect(settings.filters.map(\.name) == ["a"])
        #expect(settings[device: hub(1)] == DeviceOverride(name: "Attic", position: CGPoint(x: 1, y: 2.5)))
        #expect(settings[device: hub(2)] == DeviceOverride(position: CGPoint(x: 3, y: 4)))
        #expect(!settings.holdsEverything(in: damaged))
        #expect(try settings.holdsEverything(in: JSONEncoder().encode(settings)))
        #expect(settings.holdsEverything(in: Data(#"{"gateway": "192.0.2.1", "approvedCertificate": null}"#.utf8)))
    }
}
