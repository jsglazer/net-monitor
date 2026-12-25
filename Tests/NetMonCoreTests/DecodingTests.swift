import Foundation
@testable import NetMonCore
import Testing

@Suite("Decoding both APIs")
struct DecodingTests {
    private func json(_ text: String) -> Data { Data(text.utf8) }

    @Test("MAC addresses in any common format are one identity", arguments: [
        "02:00:00:AA:bb:0c", "02-00-00-aa-bb-0c", "0200.00aa.bb0c", "020000AABB0C", "  02:00:00:aa:bb:0c "
    ])
    func macFormats(_ text: String) {
        #expect(MACAddress(text)?.description == "02:00:00:aa:bb:0c")
    }

    @Test("Text that is not a MAC address is refused", arguments: ["", "02:00:00:aa:bb", "02:00:00:aa:bb:0g", "desktop", "192.0.2.1"])
    func notMAC(_ text: String) {
        #expect(MACAddress(text) == nil)
    }

    @Test("Extra fields are ignored")
    func officialDevice() throws {
        let rows = try UniFiDecoder.officialDevices(json("""
        {"totalCount": 1, "data": [{"id": "a", "macAddress": "02:00:00:00:00:01", "ipAddress": "192.0.2.1", "name": "SW01",
         "model": "USW", "state": "ONLINE", "features": ["switching"], "somethingNew": {"nested": [1, 2]}}]}
        """))
        #expect(rows.rows == [OfficialDeviceRow(
            mac: mac(0, 1), id: "a", name: "SW01", ip: "192.0.2.1", model: "USW", state: "ONLINE", features: ["switching"]
        )])
        #expect(rows.isComplete)
    }

    @Test("Missing, null and wrongly typed fields become nil, not a failure")
    func tolerant() throws {
        let rows = try UniFiDecoder.officialDevices(json("""
        {"data": [{"macAddress": "02:00:00:00:00:01", "name": null, "ipAddress": 12, "features": "switching", "state": ["ONLINE"]}]}
        """)).rows
        #expect(rows == [OfficialDeviceRow(mac: mac(0, 1), id: nil, name: nil, ip: nil, model: nil, state: nil, features: [])])
    }

    @Test("A row without a MAC is skipped, and the list then counts as incomplete")
    func skipped() throws {
        let rows = try UniFiDecoder.officialClients(json("""
        {"data": [{"macAddress": "02:00:00:00:00:01"}, {"mac": "02:00:00:00:00:02"}, 7]}
        """))
        #expect(rows.rows.count == 1)
        #expect(rows.skipped == 2)
        #expect(!rows.isComplete)
    }

    @Test("When no row can be read the source has failed; it is not an empty network", arguments: [
        #"{"data": [{"hardwareAddress": "02:00:00:00:00:01"}]}"#, #"{"items": []}"#, "[]", "<html>", ""
    ])
    func unrecognised(_ text: String) {
        #expect(throws: UniFiDecodingError.unrecognised) { try UniFiDecoder.officialClients(json(text)) }
    }

    @Test func emptyListIsEmpty() throws {
        #expect(try UniFiDecoder.officialClients(json(#"{"data": []}"#)).rows.isEmpty)
    }

    @Test func connectedAt() throws {
        let rows = try UniFiDecoder.officialClients(json("""
        {"data": [{"macAddress": "02:00:00:00:00:01", "connectedAt": "2025-12-25T12:00:00Z"},
                  {"macAddress": "02:00:00:00:00:02", "connectedAt": "2025-12-25T12:00:00.500Z"},
                  {"macAddress": "02:00:00:00:00:03", "connectedAt": "yesterday"}]}
        """)).rows
        #expect(rows.map(\.connectedAt) == [start, at(0.5), nil])
    }

    @Test("Rates are read from the device's own side (D10)")
    func rateDirections() throws {
        let clients = try UniFiDecoder.legacyClients(json("""
        {"data": [{"mac": "02:00:00:00:00:01", "is_wired": false, "ap_mac": "02:00:00:01:00:01", "tx_bytes-r": 900, "rx_bytes-r": 10},
                  {"mac": "02:00:00:00:00:02", "is_wired": true, "sw_mac": "02:00:00:01:00:01", "sw_port": 4,
                   "wired-tx_bytes-r": 800.5, "wired-rx_bytes-r": 20}]}
        """)).rows
        #expect(clients.map(\.rates) == [Rates(down: 900, up: 10), Rates(down: 800.5, up: 20)])
        #expect(clients.map(\.port) == [nil, 4])

        let devices = try UniFiDecoder.legacyDevices(json("""
        {"data": [{"mac": "02:00:00:01:00:01", "type": "usw", "uplink": {"uplink_mac": "02:00:00:01:00:00", "uplink_remote_port": 2,
          "rx_bytes-r": 700, "tx_bytes-r": 30}, "port_table": [{"port_idx": 1, "tx_bytes-r": 600, "rx_bytes-r": 40}]}]}
        """)).rows
        #expect(devices.first?.uplink?.rates == Rates(down: 700, up: 30))
        #expect(devices.first?.ports.first?.rates == Rates(down: 600, up: 40))
    }

    @Test("A rate that is missing, renamed, null, negative, mistyped or half there is unavailable", arguments: [
        #""is_wired": true"#, #""tx_bytes_rate": 5, "rx_bytes_rate": 5"#, #""tx_bytes-r": null, "rx_bytes-r": 5"#,
        #""tx_bytes-r": -1, "rx_bytes-r": 5"#, #""tx_bytes-r": 5"#, #""tx_bytes-r": "5", "rx_bytes-r": 5"#
    ])
    func noRate(_ fields: String) throws {
        let rows = try UniFiDecoder.legacyClients(json(
            #"{"data": [{"mac": "02:00:00:00:00:01", "ap_mac": "02:00:00:01:00:01", \#(fields)}]}"#
        )).rows
        #expect(rows.count == 1)
        #expect(rows.first?.rates == nil)
    }

    @Test("An offline device keeps its last link; unreadable ports are dropped one by one")
    func lastUplink() throws {
        let rows = try UniFiDecoder.legacyDevices(json("""
        {"data": [{"mac": "02:00:00:01:00:01", "uplink": {}, "last_uplink": {"uplink_mac": "02:00:00:01:00:00", "uplink_remote_port": 7},
                   "port_table": [{"name": "no index"}, {"port_idx": 3}, null]},
                  {"mac": "02:00:00:01:00:02", "last_uplink": {"uplink_mac": "02:00:00:01:00:00"}, "port_table": "none"},
                  {"mac": "02:00:00:01:00:03", "uplink": null}]}
        """)).rows
        #expect(rows.map { $0.uplink?.mac } == [hub(0), hub(0), nil])
        #expect(rows.first?.uplink?.remotePort == 7)
        #expect(rows.map(\.ports.count) == [1, 0, 0])
    }

    // MARK: Redacted responses from a real gateway (Network 11.1.61)

    private func fixture(_ name: String) throws -> Data {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try Data(contentsOf: tests.appendingPathComponent("Fixtures/Captured/\(name).json"))
    }

    @Test func capturedOfficial() throws {
        let devices = try UniFiDecoder.officialDevices(fixture("official-devices"))
        #expect(devices.rows.count == 4)
        #expect(devices.isComplete)
        #expect(devices.rows.allSatisfy { $0.id != nil && $0.name != nil && $0.ip != nil })
        #expect(Set(devices.rows.compactMap(\.state)) == ["ONLINE", "OFFLINE"])
        let clients = try UniFiDecoder.officialClients(fixture("official-clients"))
        #expect(clients.rows.count == 3)
        #expect(clients.rows.allSatisfy { $0.connectedAt != nil && $0.uplinkDeviceID != nil })
        #expect(try UniFiDecoder.sites(fixture("official-sites")).first?.internalReference == "default")
    }

    @Test func capturedLegacy() throws {
        let devices = try UniFiDecoder.legacyDevices(fixture("legacy-devices")).rows
        #expect(devices.prefix(3).map(\.type) == ["udm", "usw", "uap"])
        #expect(devices.map { $0.uptime != nil } == [true, true, true, false])
        #expect(devices.prefix(3).allSatisfy { $0.uplink?.rates != nil })
        #expect(devices.last?.uplink?.mac != nil)
        let clients = try UniFiDecoder.legacyClients(fixture("legacy-clients")).rows
        #expect(clients.map { $0.rates != nil } == [true, false, true])
        #expect(clients.allSatisfy { $0.parent != nil })
        let remembered = try UniFiDecoder.rememberedClients(fixture("legacy-users")).rows
        #expect(remembered.map { $0.parent != nil } == [true, false])
        #expect(remembered.allSatisfy { $0.lastSeen != nil })
    }
}
