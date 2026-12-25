import Foundation
import NetMonCore
@testable import NetMonServices
import Testing

/// A fake clock, network, pinger, Keychain and disk: nothing here waits, connects or writes.
@MainActor
@Suite("Monitor")
struct MonitorTests {
    private let time = FakeTime()
    private let http = FakeHTTP()
    private let pinger = FakePinger()
    private let store = MemoryStore(apiKey: "k")

    private func relaunch() -> Monitor {
        Monitor(time: time, pinger: pinger, credentials: store, store: store) { [http] _ in http }
    }

    private func makeMonitor() throws -> Monitor {
        var settings = AppSettings()
        settings.gateway = "192.0.2.1"
        settings.approvedCertificate = "approved"
        try store.write(JSONEncoder().encode(settings), to: "settings.json")
        return relaunch()
    }

    private func count(_ suffix: String) -> Int { http.paths.count { $0.hasSuffix(suffix) } }

    /// Runs every step once a second.
    private func run(_ monitor: Monitor, seconds: Int) async {
        for _ in 0..<seconds {
            time.advance(1)
            await monitor.pollStep()
            await monitor.legacyStep()
            await monitor.pingStep()
        }
    }

    @Test func pollsAndMerges() async throws {
        let monitor = try makeMonitor()
        #expect(monitor.connection == .connecting)
        await monitor.pollStep()
        await monitor.legacyStep()
        #expect(monitor.connection == .connected)
        #expect(monitor.legacyState == .working)
        #expect(monitor.model.known.count == 3)
        #expect(monitor.model.topology.detached.isEmpty)
        #expect(http.paths.count == 6)
    }

    @Test("Two polls never overlap")
    func noOverlap() async throws {
        let monitor = try makeMonitor()
        http.holdNext()
        let first = Task { await monitor.pollStep() }
        while !http.isHolding { await Task.yield() }
        time.advance(60)
        await monitor.pollStep()
        await monitor.pollStep()
        #expect(http.paths.count == 1)
        http.release()
        await first.value
        #expect(http.mostActive == 1)
        #expect(count("/devices") == 1)
    }

    @Test("Every 4 seconds while visible, every 15 while hidden, not at all while asleep")
    func cadence() async throws {
        let monitor = try makeMonitor()
        await monitor.pollStep()
        await run(monitor, seconds: 40)
        #expect(count("/devices") == 11)
        monitor.setVisible(false)
        #expect(monitor.model.staleAfter == 45)
        await run(monitor, seconds: 60)
        #expect(count("/devices") == 15)
        monitor.setAsleep(true)
        let pings = pinger.asked.count
        await run(monitor, seconds: 100)
        #expect(count("/devices") == 15)
        #expect(pinger.asked.count == pings)
        monitor.setAsleep(false)
        await run(monitor, seconds: 1)
        #expect(count("/devices") == 16)
    }

    @Test("After 401 or 403 nothing is sent until the user acts", arguments: [401, 403])
    func refused(_ status: Int) async throws {
        let monitor = try makeMonitor()
        http.setAnswer { _ in .success(HTTPResponse(status: status)) }
        await monitor.pollStep()
        #expect(monitor.connection == .refused)
        await run(monitor, seconds: 2000)
        monitor.setAsleep(true)
        monitor.setAsleep(false)
        await run(monitor, seconds: 10)
        #expect(http.paths.count == 1)
        monitor.retry()
        await monitor.pollStep()
        #expect(http.paths.count == 2)
    }

    @Test("A rate limit from either API silences both for 15 minutes", arguments: ["/v1/sites", "/stat/device", "/rest/user"])
    func rateLimited(_ path: String) async throws {
        let monitor = try makeMonitor()
        http.setAnswer { asked in asked.hasSuffix(path) ? .success(HTTPResponse(status: 429)) : smallNetwork(asked) }
        await monitor.pollStep()
        await monitor.legacyStep()
        let limited = Monitor.Connection.rateLimited(until: start.addingTimeInterval(900))
        #expect(monitor.connection == limited)
        let sent = http.paths.count
        monitor.retry()
        #expect(monitor.connection == limited)
        await run(monitor, seconds: 899)
        #expect(http.paths.count == sent)
        await run(monitor, seconds: 1)
        #expect(http.paths.count > sent)
    }

    @Test("Failures back off, and count as one lost gateway")
    func backoff() async throws {
        let monitor = try makeMonitor()
        await monitor.pollStep()
        http.setAnswer { _ in .failure(.unreachable("offline")) }
        await run(monitor, seconds: 120)
        // at 4, 8, 16, 32 and 64 seconds
        #expect(count("/devices") == 6)
        #expect(monitor.connection == .lost("offline"))
        #expect(monitor.model.log.entries.map(\.kind) == [.gatewayLost])
    }

    @Test("A certificate that is not the approved one stops everything until it is approved")
    func certificate() async throws {
        let monitor = try makeMonitor()
        http.setAnswer { _ in .failure(.certificateChanged("new")) }
        await run(monitor, seconds: 1000)
        #expect(monitor.connection == .certificateChanged("new"))
        #expect(http.paths.count == 1)
        monitor.approveCertificate("something else")
        #expect(monitor.settings.approvedCertificate == "approved")
        monitor.approveCertificate("new")
        #expect(monitor.settings.approvedCertificate == "new")
        http.setAnswer(smallNetwork)
        await monitor.pollStep()
        #expect(monitor.connection == .connected)
    }

    @Test("Another gateway needs its own approval; without a key nothing is sent")
    func reconfigure() async throws {
        let monitor = try makeMonitor()
        try monitor.configure(gateway: #require(GatewayAddress("192.0.2.9")), apiKey: nil)
        #expect(monitor.settings.approvedCertificate == nil)
        #expect(store.apiKey() == "k")
        monitor.forgetKey()
        #expect(monitor.connection == .notConfigured)
        await run(monitor, seconds: 20)
        #expect(http.paths.isEmpty)
        #expect(pinger.asked.isEmpty)
    }

    @Test("A legacy API that fails or refuses leaves the official side working", arguments: [403, 404, 500])
    func legacyFails(_ status: Int) async throws {
        let monitor = try makeMonitor()
        http.setAnswer { asked in asked.contains("/api/s/") ? .success(HTTPResponse(status: status)) : smallNetwork(asked) }
        await run(monitor, seconds: 20)
        #expect(monitor.connection == .connected)
        #expect(monitor.legacyState == (status == 403 ? .refused : .failing))
        #expect(count("/devices") == 5)
        #expect(monitor.model.topology.nodes.count == 3)
        if status == 403 { #expect(count("/stat/device") == 1) }
    }

    @Test("The remembered-client list is read every 5 minutes")
    func rememberedList() async throws {
        let monitor = try makeMonitor()
        await run(monitor, seconds: 600)
        #expect(count("/rest/user") == 2)
    }

    @Test("Infrastructure is pinged every 5 seconds and other clients every 30")
    func pings() async throws {
        let monitor = try makeMonitor()
        await run(monitor, seconds: 30)
        #expect(pinger.asked.count == 6)
        #expect(pinger.asked.first == ["192.0.2.1", "192.0.2.2", "198.51.100.1"])
        #expect(pinger.asked.dropFirst().allSatisfy { $0 == ["192.0.2.1", "192.0.2.2"] })
    }

    @Test("Devices and positions survive a restart; an unreadable file is set aside, not overwritten")
    func restart() async throws {
        let first = try makeMonitor()
        await run(first, seconds: 1)
        try first.move(#require(MACAddress("02:00:00:01:00:01")), to: CGPoint(x: 700, y: 50))
        first.change { $0.offlineDays = 7 }
        first.stop()
        store.write(Data("{".utf8), to: "events.json")
        let second = relaunch()
        #expect(second.settings == first.settings)
        #expect(second.model.layout == first.model.layout)
        #expect(second.model.known.keys.sorted() == first.model.known.keys.sorted())
        #expect(second.storageProblem?.contains("events.json") == true)
        #expect(store.read("events.json.unreadable") == Data("{".utf8))
    }

    @Test("The key is never written to a file")
    func keyStaysOut() async throws {
        store.setAPIKey("very-secret-key")
        let monitor = try makeMonitor()
        await run(monitor, seconds: 5)
        monitor.save()
        for name in ["settings.json", "devices.json", "events.json", "layout.json"] {
            let text = String(bytes: store.read(name) ?? Data(), encoding: .utf8) ?? ""
            #expect(!text.contains("very-secret-key"))
        }
    }

    @Test("Replay mode shows the whole sample network, and its script plays")
    func replay() async throws {
        let monitor = try Replay.makeMonitor(time: time)
        await run(monitor, seconds: 45)
        let nodes = monitor.model.topology.nodes.values
        #expect(monitor.connection == .connected)
        #expect(nodes.count(where: \.isHub) == 24)
        // 73 connected and 4 of the 5 remembered; the fifth was last seen 400 days ago
        #expect(nodes.count { !$0.isHub } == 77)
        #expect(monitor.model.log.entries.map(\.text) == ["sensor-46 left", "AP-Garden down"])
        var state = ViewState()
        // under 5 minutes when the sample starts, and 45 seconds have passed
        state.filterText = "uptime < 0:05:45"
        #expect(Dashboard(monitor.model, state, at: time.now).clients.count == 2)
    }
}
