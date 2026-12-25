import Foundation
@testable import NetMonCore
import Testing

@Suite("Status, ping and age")
struct StatusTests {
    struct Row: Sendable, CustomTestStringConvertible {
        var unifi: UniFiStatus?
        var ping: PingReading
        var answered: Bool
        var alwaysOn: Bool
        var stale: Bool
        var testDescription: String {
            "\(unifi?.title ?? "none"), ping \(ping), answered \(answered), always-on \(alwaysOn), stale \(stale)"
        }
    }

    /// Every combination of UniFi status, ping result, ping history, always-on and age: 4 × 3 × 2 × 2 × 2.
    static let rows: [Row] = {
        var rows: [Row] = []
        for unifi in [UniFiStatus.online, .offline, .busy("Updating"), nil] {
            for ping in PingReading.allCases {
                for bits in 0..<8 {
                    rows.append(Row(unifi: unifi, ping: ping, answered: bits & 1 > 0, alwaysOn: bits & 2 > 0, stale: bits & 4 > 0))
                }
            }
        }
        return rows
    }()

    /// The expected state, written as the rules read in D6 rather than as the code computes it.
    private func expected(_ row: Row) -> DisplayStatus {
        switch (row.unifi, row.ping, row.answered, row.stale) {
        case (nil, _, _, _): DisplayStatus(health: .unknown)
        case (.busy, _, _, let stale): DisplayStatus(health: .unknown, isStale: stale)
        case (.online, .notAnswering, true, false): DisplayStatus(health: .disagree, delta: .silentToPing)
        case (.online, _, _, let stale): DisplayStatus(health: .up, isStale: stale)
        case (.offline, .answering, _, false): DisplayStatus(health: .disagree, delta: .answersPingOnly)
        case (.offline, _, _, let stale): DisplayStatus(health: row.alwaysOn ? .down : .away, isStale: stale)
        }
    }

    @Test("Every combination", arguments: rows)
    func table(_ row: Row) {
        let result = DisplayStatus.evaluate(
            unifi: row.unifi, ping: row.ping, hasAnsweredPing: row.answered, isAlwaysOn: row.alwaysOn, isStale: row.stale
        )
        #expect(result == expected(row))
    }

    @Test func tableIsComplete() { #expect(Self.rows.count == 96) }

    @Test("Three misses in a row count as not answering; one reply resets them")
    func pingMisses() {
        var model = Synthetic.model()
        let results: [(Double?, Health)] = [(0.002, .up), (nil, .up), (nil, .up), (nil, .disagree), (0.002, .up)]
        for (second, (latency, health)) in results.enumerated() {
            model.applyPing([hub(1): latency], at: at(Double(second)))
            #expect(model.view(hub(1), at: at(Double(second)))?.status.health == health)
        }
    }

    @Test("A client that leaves is grey at once, amber only if it answers afterwards, and pinged until it stops")
    func leaving() {
        var model = NetworkModel()
        let hubs = RowSet(rows: [hubRow(0), hubRow(1)])
        model.applyOfficial(devices: hubs, clients: RowSet(rows: [clientRow(1), clientRow(2)]), at: start)
        model.applyPing([client(1): 0.002], at: at(1))
        model.applyOfficial(devices: hubs, clients: RowSet(rows: [clientRow(2)]), at: at(4))
        func health(_ time: Double) -> Health? { model.view(client(1), at: at(time))?.status.health }
        func isPinged() -> Bool { model.pingTargets(selected: nil).contains { $0.mac == client(1) } }
        #expect(health(4) == .away)
        #expect(isPinged())
        model.applyPing([client(1): 0.002], at: at(6))
        #expect(health(6) == .disagree)
        for time in [11.0, 12, 13] { model.applyPing([client(1): nil], at: at(time)) }
        #expect(health(13) == .away)
        #expect(!isPinged())
    }

    @Test("A device that never answered pings is not in disagreement")
    func neverAnswered() {
        var model = Synthetic.model()
        for second in 1...5 { model.applyPing([client(1): nil], at: at(Double(second))) }
        #expect(model.view(client(1), at: at(5))?.status.health == .up)
        #expect(model.info(client(1), at: at(5)).first { $0.label == "Ping" }?.value == "Never answered")
    }

    @Test("Losing the gateway makes data stale, with its age, and turns nothing red or grey")
    func outage() {
        var model = Synthetic.model()
        model.applyPing([hub(1): 0.002], at: start)
        for second in stride(from: 4.0, through: 40, by: 4) {
            model.pollFailed(at: at(second))
            // the Mac's own link may be down, so these misses prove nothing
            model.applyPing([hub(1): nil], at: at(second))
        }
        #expect(model.view(hub(1), at: at(12))?.status == DisplayStatus(health: .up))
        let view = model.view(hub(1), at: at(40))
        #expect(view?.status == DisplayStatus(health: .up, isStale: true))
        #expect(view?.staleAge == "40 s ago")
        #expect(view?.rates == .unavailable)
        // back in contact: the old misses are forgotten
        model.applyOfficial(devices: Synthetic.devices, clients: Synthetic.clientRows, at: at(44))
        #expect(model.view(hub(1), at: at(44))?.status == DisplayStatus(health: .up))
    }

    @Test("Infrastructure offline when first seen is grey; online when first seen turns red")
    func alwaysOnDefaults() {
        var model = NetworkModel()
        model.applyOfficial(devices: RowSet(rows: [hubRow(0), hubRow(1, state: "OFFLINE"), hubRow(2)]), clients: nil, at: start)
        #expect(model.view(hub(1), at: start)?.status.health == .away)
        let bothOff = RowSet(rows: [hubRow(0), hubRow(1, state: "OFFLINE"), hubRow(2, state: "OFFLINE")])
        model.applyOfficial(devices: bothOff, clients: nil, at: at(4))
        #expect(model.view(hub(2), at: at(4))?.status.health == .down)

        var settings = AppSettings()
        settings[device: hub(1)].alwaysOn = true
        settings[device: hub(2)].alwaysOn = false
        model.update(settings, at: at(4))
        #expect(model.view(hub(1), at: at(4))?.status.health == .down)
        #expect(model.view(hub(2), at: at(4))?.status.health == .away)
    }

    @Test("Client uptime is labelled by what it measures")
    func uptimeLabels() {
        let model = Synthetic.model()
        #expect(model.info(client(1), at: start).contains { $0.label == "Connected for" && $0.value == "01:00:00" })
        #expect(!model.info(client(1), at: start).contains { $0.label == "Uptime" })
        #expect(model.info(hub(1), at: start).contains { $0.label == "Uptime" && $0.value == "1d 01:00:00" })
    }

    @Test func formats() {
        #expect(Format.rate(0) == "0 bps")
        #expect(Format.rate(125) == "1.0 kbps")
        #expect(Format.rate(1_250_000) == "10 Mbps")
        #expect(Format.rate(118_000_000) == "944 Mbps")
        #expect(Format.age(59) == "59 s ago")
        #expect(Format.age(7300) == "2 h ago")
        #expect(Format.duration(-5) == "00:00:00")
        #expect(Format.milliseconds(0.0123) == "12.3 ms")
    }
}

@Suite("Bandwidth")
struct BandwidthTests {
    private let port = LegacyPort(index: 4, name: nil, rates: Rates(down: 500, up: 50))

    /// Clients 1 and up on SW01, with the given legacy rows.
    private func model(_ clients: [LegacyClientRow], port: LegacyPort) -> NetworkModel {
        var model = NetworkModel()
        let rows = (1...clients.count).map { clientRow($0) }
        model.applyOfficial(devices: RowSet(rows: [hubRow(0), hubRow(1)]), clients: RowSet(rows: rows), at: start)
        model.applyLegacy(
            devices: RowSet(rows: [legacyHub(0, parent: nil), legacyHub(1, parent: 0, ports: [port])]), clients: RowSet(rows: clients),
            at: start
        )
        return model
    }

    @Test func ownRate() {
        let model = model([legacyClient(1, port: 4, rates: Rates(down: 9, up: 8))], port: port)
        #expect(model.view(client(1), at: start)?.rates == .available(Rates(down: 9, up: 8), .device))
    }

    @Test("A client alone on its port shows the port's rate, labelled")
    func portRate() {
        let model = model([legacyClient(1, port: 4)], port: port)
        #expect(model.view(client(1), at: start)?.rates == .available(Rates(down: 500, up: 50), .port))
        #expect(model.info(client(1), at: start).contains { $0.label == "Down" && $0.note == "port rate" })
    }

    @Test("Clients sharing a port have no rate of their own")
    func sharedPort() {
        let model = model([legacyClient(1, port: 4), legacyClient(2, port: 4)], port: port)
        #expect(model.view(client(1), at: start)?.rates == .unavailable)
    }

    @Test("Without rate fields, bandwidth is unavailable, never zero")
    func noFields() {
        let model = model([legacyClient(1, port: 4)], port: LegacyPort(index: 4, name: nil, rates: nil))
        #expect(model.view(client(1), at: start)?.rateText == "no rate")
        #expect(model.info(client(1), at: start).contains { $0.label == "Bandwidth" && $0.value == "unavailable" })
    }

    @Test("When the legacy API stops, status keeps working, links stay with their age and rates go")
    func legacyFails() {
        var model = model([legacyClient(1, port: 4, rates: Rates(down: 9, up: 8))], port: port)
        for second in stride(from: 4.0, through: 60, by: 4) {
            model.applyOfficial(devices: RowSet(rows: [hubRow(0), hubRow(1)]), clients: RowSet(rows: [clientRow(1)]), at: at(second))
        }
        model.rebuildTopology(at: at(60))
        #expect(model.view(hub(1), at: at(60))?.status == DisplayStatus(health: .up))
        #expect(model.view(client(1), at: at(60))?.rates == .unavailable)
        #expect(model.topology.path(to: client(1))?.nodes == [hub(0), hub(1), client(1)])
        #expect(model.info(hub(1), at: at(60)).first { $0.label == "Attached to" }?.note == "last known, 1 min ago")
    }
}
