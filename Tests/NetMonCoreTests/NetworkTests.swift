import Foundation
@testable import NetMonCore
import Testing

@Suite("Networks")
struct NetworkTests {
    /// Clients 1 and 2 are on IoT, 3 on Guest and 4 on no known network. All hang off SW01 but 2, which is on SW02.
    private func model() -> NetworkModel {
        var model = NetworkModel()
        let clients = [clientRow(1), clientRow(2, on: 2), clientRow(3), clientRow(4)]
        model.applyOfficial(devices: RowSet(rows: (0...3).map { hubRow($0) }), clients: RowSet(rows: clients), at: start)
        var second = legacyClient(2, port: 2, network: "IoT")
        second.parent = hub(2)
        let rows = [legacyClient(1, port: 1, network: "IoT"), second, legacyClient(3, port: 3, network: "Guest"), legacyClient(4, port: 4)]
        model.applyLegacy(
            devices: RowSet(rows: (0...3).map { legacyHub($0, parent: $0 == 0 ? nil : 0) }), clients: RowSet(rows: rows), at: start
        )
        model.rebuildTopology(at: start)
        return model
    }

    private func dashboard(_ network: NetworkChoice, _ edit: (inout ViewState) -> Void = { _ in }) -> Dashboard {
        var state = ViewState()
        state.network = network
        edit(&state)
        return Dashboard(model(), state, at: start)
    }

    private func bright(_ dashboard: Dashboard) -> Set<MACAddress> {
        Set(dashboard.scene.nodes.filter { !$0.isDimmed }.map(\.mac))
    }

    @Test("All comes first, then the networks by name, then Unknown; the gateway counts only in All")
    func list() {
        let entries = dashboard(.all).networks
        #expect(entries.map(\.choice) == [.all, .named("Guest"), .named("IoT"), .named("LAN"), .unknown])
        #expect(entries.map(\.count) == [8, 1, 2, 3, 1])
    }

    @Test("All filters nothing")
    func all() {
        let all = dashboard(.all)
        #expect(!all.filter.isActive)
        #expect(all.clients.count == 4)
        #expect(all.clientsTitle == "all")
    }

    @Test("A network keeps its own devices and the infrastructure that carries them")
    func one() {
        let iot = dashboard(.named("IoT"))
        #expect(Set(iot.clients.map(\.mac)) == [client(1), client(2)])
        #expect(Set(iot.infrastructure.map(\.mac)) == [hub(0), hub(1), hub(2)])
        #expect(iot.filter.matches == [client(1), client(2)])
        #expect(bright(iot) == [client(1), client(2), hub(0), hub(1), hub(2)])
        #expect(iot.clientsTitle == "IoT")
        #expect(!iot.hasTypedFilter)
        #expect(dashboard(.unknown).clients.map(\.mac) == [client(4)])
    }

    @Test("A network and a typed filter both apply")
    func withFilter() {
        let both = dashboard(.named("IoT")) { $0.filterText = "on SW01" }
        #expect(both.clients.map(\.mac) == [client(1)])
        #expect(both.clientsTitle == "IoT, matching")
        let none = dashboard(.named("Guest")) { $0.filterText = "client-1" }
        #expect(none.clients.isEmpty)
        #expect(none.filter.message == "No matches")
        // an incomplete filter leaves the network alone
        let wrong = dashboard(.named("IoT")) { $0.filterText = "uptime < soon" }
        #expect(wrong.clients.count == 2)
        #expect(wrong.filter.message != nil)
    }

    @Test("A chosen switch shows only its clients on the network")
    func withHub() {
        let both = dashboard(.named("IoT")) {
            $0.chosenHubs = [hub(1)]
            $0.dimsOthers = true
        }
        #expect(both.clients.map(\.mac) == [client(1)])
        #expect(both.clientsTitle == "IoT, SW01")
        #expect(bright(both) == [hub(1), client(1)])
    }

    @Test("A network that has gone counts as All")
    func gone() {
        let gone = dashboard(.named("Old"))
        #expect(gone.network == .all)
        #expect(gone.clients.count == 4)
    }

    @Test("Without the legacy API there is only All")
    func noNames() {
        var model = NetworkModel()
        model.applyOfficial(devices: RowSet(rows: [hubRow(0)]), clients: RowSet(rows: [clientRow(1, on: 0)]), at: start)
        model.rebuildTopology(at: start)
        #expect(Dashboard(model, ViewState(), at: start).networks.map(\.choice) == [.all])
    }

    @Test("Hidden offline devices aren't counted, and an offline client keeps its network")
    func offline() {
        var model = model()
        model.applyOfficial(devices: nil, clients: RowSet(rows: [clientRow(1), clientRow(3), clientRow(4)]), at: at(10))
        var state = ViewState()
        state.network = .named("IoT")
        #expect(Dashboard(model, state, at: at(10)).clients.count == 2)
        var settings = AppSettings()
        settings.hidesOffline = true
        model.update(settings, at: at(10))
        let shown = Dashboard(model, state, at: at(10))
        #expect(shown.clients.map(\.mac) == [client(1)])
        #expect(shown.networks.first { $0.choice == .named("IoT") }?.count == 1)
    }

    @Test("A client that changes network moves, and the Info pane names it")
    func moves() {
        var model = model()
        model.applyLegacy(devices: nil, clients: RowSet(rows: [legacyClient(1, port: 1, network: "LAN")]), at: at(5))
        #expect(model.info(client(1), at: at(5)).first { $0.label == "Network" }?.value == "LAN")
        #expect(model.networks(of: [client(1)]) == [.named("LAN"): [client(1)]])
    }

    @Test func decoding() throws {
        let clients = try UniFiDecoder.legacyClients(Data("""
        {"data": [{"mac": "02:00:00:00:00:01", "network": "IoT", "last_connection_network_name": "LAN"},
                  {"mac": "02:00:00:00:00:02", "network": "", "last_connection_network_name": "LAN"},
                  {"mac": "02:00:00:00:00:03", "network": 7}]}
        """.utf8)).rows
        #expect(clients.map(\.network) == ["IoT", "LAN", nil])
        let users = try UniFiDecoder.rememberedClients(Data(
            #"{"data": [{"mac": "02:00:00:00:00:01", "last_connection_network_name": "Guest"}]}"#.utf8
        )).rows
        #expect(users.map(\.network) == ["Guest"])
        let devices = try UniFiDecoder.legacyDevices(Data(
            #"{"data": [{"mac": "02:00:00:00:00:01", "connection_network_name": "LAN"}]}"#.utf8
        )).rows
        #expect(devices.map(\.network) == ["LAN"])
    }

    @Test("Devices saved before networks were recorded still load")
    func oldFile() throws {
        let device = KnownDevice(mac: client(1), role: .client)
        let data = try JSONEncoder().encode(device)
        #expect(!String(decoding: data, as: UTF8.self).contains("network\""))
        #expect(try JSONDecoder().decode(KnownDevice.self, from: data) == device)
    }
}
