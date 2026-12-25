import Foundation
@testable import NetMonCore
import Testing

@Suite("Events")
struct EventTests {
    private static let bothUp = [hubRow(0), hubRow(1)]
    private static let switchOff = [hubRow(0), hubRow(1, state: "OFFLINE")]

    private func poll(_ model: inout NetworkModel, _ times: Double..., hubs: [OfficialDeviceRow] = bothUp, clients: [OfficialClientRow]) {
        for time in times { model.applyOfficial(devices: RowSet(rows: hubs), clients: RowSet(rows: clients), at: at(time)) }
    }

    private func kinds(_ model: NetworkModel) -> [NetworkEvent.Kind] { model.log.entries.map(\.kind) }

    private let two = [clientRow(1), clientRow(2)]

    private func baseline() -> NetworkModel {
        var model = NetworkModel()
        poll(&model, 0, clients: two)
        return model
    }

    @Test("The very first poll of an empty app logs nothing")
    func firstRun() { #expect(baseline().log.entries.isEmpty) }

    @Test("Infrastructure that is offline when first seen logs nothing")
    func offlineAtFirst() {
        var model = NetworkModel()
        poll(&model, 0, 4, 8, hubs: Self.switchOff, clients: two)
        #expect(model.log.entries.isEmpty)
    }

    @Test("An always-on device is down after two polls agree, dated from the first; then up the same way")
    func downAndUp() {
        var model = baseline()
        poll(&model, 4, hubs: Self.switchOff, clients: two)
        #expect(model.log.entries.isEmpty)
        poll(&model, 8, 12, hubs: Self.switchOff, clients: two)
        #expect(kinds(model) == [.down])
        #expect(model.log.entries.first?.at == at(4))
        #expect(model.log.entries.first?.text == "SW01 down")
        poll(&model, 16, 20, clients: two)
        #expect(kinds(model) == [.down, .up])
    }

    @Test("Other devices leave and join")
    func leftAndJoined() {
        var model = baseline()
        poll(&model, 4, 8, clients: [clientRow(1)])
        poll(&model, 12, 16, clients: two)
        #expect(kinds(model) == [.left, .joined])
        #expect(model.log.entries.allSatisfy { $0.mac == client(2) })
    }

    @Test("One missed poll is not an event, however often it happens")
    func briefMiss() {
        var model = baseline()
        for time in stride(from: 4.0, through: 40, by: 8) {
            poll(&model, time, clients: [clientRow(1)])
            poll(&model, time + 4, clients: two)
        }
        #expect(model.log.entries.isEmpty)
    }

    @Test("A list with unreadable rows proves nothing about the devices it leaves out")
    func incompleteList() {
        var model = baseline()
        for time in [4.0, 8, 12] {
            model.applyOfficial(devices: nil, clients: RowSet(rows: [clientRow(1)], skipped: 1), at: at(time))
        }
        #expect(model.log.entries.isEmpty)
        #expect(model.view(client(2), at: at(8))?.status.health == .up)
    }

    @Test("A new device is logged once, at once")
    func newDevice() {
        var model = baseline()
        poll(&model, 4, 8, 12, clients: two + [clientRow(3)])
        #expect(kinds(model) == [.newDevice])
        #expect(model.log.entries.first?.text == "client-3 is new")
    }

    @Test("A new address updates the same device")
    func changedIP() {
        var model = baseline()
        poll(&model, 4, 8, clients: [clientRow(1, ip: "203.0.113.9"), clientRow(2)])
        #expect(kinds(model) == [.changedIP(from: "198.51.100.2", to: "203.0.113.9")])
        #expect(model.known.count == 4)
        #expect(model.view(client(1), at: at(8))?.ip == "203.0.113.9")
    }

    @Test("A gateway outage with 97 devices is one event, and its end is another")
    func outage() {
        var model = Synthetic.model()
        for time in stride(from: 4.0, through: 400, by: 4) { model.pollFailed(at: at(time)) }
        #expect(kinds(model) == [.gatewayLost])
        #expect(model.log.entries.first?.at == at(4))
        // a restarted gateway lists clients only as they come back
        for time in [404.0, 408] { model.applyOfficial(devices: Synthetic.devices, clients: RowSet(rows: []), at: at(time)) }
        for time in stride(from: 412.0, through: 700, by: 4) {
            model.applyOfficial(devices: Synthetic.devices, clients: Synthetic.clientRows, at: at(time))
        }
        #expect(kinds(model) == [.gatewayLost, .gatewayRestored])
    }

    @Test("A device that really went away during an outage is reported once things settle")
    func goneAfterOutage() {
        var model = baseline()
        for time in [4.0, 8] { model.pollFailed(at: at(time)) }
        for time in stride(from: 12.0, through: 160, by: 4) { poll(&model, time, clients: [clientRow(1)]) }
        #expect(kinds(model) == [.gatewayLost, .gatewayRestored, .left])
    }

    @Test("One failed poll is not an outage")
    func oneFailure() {
        var model = baseline()
        model.pollFailed(at: at(4))
        poll(&model, 8, clients: two)
        #expect(model.log.entries.isEmpty)
    }

    @Test("After waking, only new devices and changed addresses are logged from the first poll")
    func wake() {
        var model = baseline()
        model.resetBaseline()
        poll(&model, 9000, 9004, clients: [clientRow(1, ip: "203.0.113.9"), clientRow(3)])
        #expect(kinds(model) == [.changedIP(from: "198.51.100.2", to: "203.0.113.9"), .newDevice])
        #expect(model.view(client(2), at: at(9004))?.status.health == .away)
    }

    @Test("Launching away from home is not a lost gateway")
    func neverConnected() {
        var model = NetworkModel(known: Array(baseline().known.values))
        for time in [4.0, 8, 12] { model.pollFailed(at: at(time)) }
        #expect(model.log.entries.isEmpty)
    }

    @Test("Clients UniFi remembers are added silently, and joining later is not new")
    func remembered() {
        var model = baseline()
        let row = RememberedClientRow(
            mac: client(9), name: "tablet", hostname: nil, ip: nil, isWired: false, lastSeen: at(-86400), parent: hub(1), port: nil
        )
        model.applyRemembered(RowSet(rows: [row]), at: at(2))
        poll(&model, 4, clients: two)
        poll(&model, 8, 12, clients: two + [clientRow(9)])
        #expect(kinds(model) == [.joined])
    }

    @Test func logKeepsTheLatest5000() {
        var log = EventLog()
        for number in 1...5010 { log.append(NetworkEvent(at: at(Double(number)), kind: .up, mac: hub(1), name: "SW01")) }
        #expect(log.entries.count == 5000)
        #expect(log.entries.first?.id == 11)
        #expect(log.entries.last?.id == 5010)
    }
}

@Suite("Schedules")
struct ScheduleTests {
    @Test("A poll that has not finished blocks the next")
    func noOverlap() {
        var policy = PollPolicy(interval: 4)
        let first = policy.begin(at: start)
        let second = policy.begin(at: at(100))
        policy.finish(.success, at: at(100))
        let third = policy.begin(at: at(100))
        #expect([first, second, third] == [true, false, true])
    }

    @Test func cadence() {
        var policy = PollPolicy(interval: 4)
        _ = policy.begin(at: start)
        policy.finish(.success, at: at(1))
        #expect(!policy.isDue(at: at(3.9)))
        #expect(policy.isDue(at: at(4)))
        policy.setInterval(15)
        #expect(policy.nextDue == at(15))
        #expect(policy.staleAfter == 45)
    }

    @Test func backoff() {
        var policy = PollPolicy(interval: 4)
        var now = start
        var waits: [Double] = []
        for _ in 0..<7 {
            _ = policy.begin(at: now)
            policy.finish(.failure, at: now)
            let next = policy.nextDue ?? now
            waits.append(next.timeIntervalSince(now))
            now = next
        }
        #expect(waits == [4, 8, 16, 32, 60, 60, 60])
        _ = policy.begin(at: now)
        policy.finish(.success, at: now)
        #expect(policy.nextDue == now.addingTimeInterval(4))
    }

    @Test("After a refused key or a changed certificate nothing is polled until the user acts", arguments: [
        PollPolicy.Outcome.refused, .certificate
    ])
    func stops(_ outcome: PollPolicy.Outcome) {
        var policy = PollPolicy(interval: 4)
        _ = policy.begin(at: start)
        policy.finish(outcome, at: start)
        #expect(!policy.isDue(at: at(1e9)))
        policy.pollSoon()
        #expect(!policy.isDue(at: at(1e9)))
        policy.userActed()
        #expect(policy.isDue(at: at(1)))
    }

    @Test("A rate limit waits at least 15 minutes, even if the user retries", arguments: [(0.0, 900.0), (30, 900), (3600, 3600)])
    func rateLimit(retryAfter: Double, wait: Double) {
        var policy = PollPolicy(interval: 4)
        _ = policy.begin(at: start)
        policy.finish(.rateLimited(retryAfter: retryAfter == 0 ? nil : retryAfter), at: start)
        policy.userActed()
        #expect(!policy.isDue(at: at(wait - 1)))
        #expect(policy.isDue(at: at(wait)))
    }

    @Test func pingIntervals() {
        func target(_ number: Int, close: Bool, last: Double?) -> PingPlan.Target {
            .init(mac: client(number), ip: "192.0.2.1", isWatchedClosely: close, lastTried: last.map(at))
        }
        let targets = [target(1, close: true, last: 0), target(2, close: false, last: 0), target(3, close: false, last: nil)]
        #expect(PingPlan.due(targets, at: at(4)).map(\.mac) == [client(3)])
        #expect(PingPlan.due(targets, at: at(5)).map(\.mac) == [client(1), client(3)])
        #expect(PingPlan.due(targets, at: at(30)).count == 3)
    }

    @Test("Infrastructure, always-on and selected devices are pinged closely; offline clients are not pinged")
    func pingTargets() {
        var settings = AppSettings()
        settings[device: client(1)].alwaysOn = true
        var model = NetworkModel(settings: settings)
        for last in [4, 3] {
            let clients = (1...last).map { clientRow($0) }
            model.applyOfficial(devices: RowSet(rows: [hubRow(0), hubRow(1, state: "OFFLINE")]), clients: RowSet(rows: clients), at: start)
        }
        let targets = model.pingTargets(selected: client(2))
        #expect(Set(targets.filter(\.isWatchedClosely).map(\.mac)) == [hub(0), hub(1), client(1), client(2)])
        #expect(targets.filter { !$0.isWatchedClosely }.map(\.mac) == [client(3)])
    }
}
