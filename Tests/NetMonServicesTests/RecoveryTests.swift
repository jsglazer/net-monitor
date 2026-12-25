import Foundation
import NetMonCore
@testable import NetMonServices
import Synchronization
import Testing

/// A disk whose reads or writes can be made to fail.
private final class FaultyStore: DataStore {
    let files = MemoryStore()
    let unreadable: String?
    let failsWrites = Mutex(false)

    init(unreadable: String? = nil) { self.unreadable = unreadable }

    func read(_ name: String) throws -> Data? {
        if name == unreadable { throw CocoaError(.fileReadUnknown) }
        return files.read(name)
    }

    func write(_ data: Data, to name: String) throws {
        if failsWrites.withLock({ $0 }) { throw CocoaError(.fileWriteOutOfSpace) }
        files.write(data, to: name)
    }

    func setAside(_ name: String) { files.setAside(name) }
}

@MainActor
@Suite("Recovery")
struct RecoveryTests {
    private let time = FakeTime()
    private let http = FakeHTTP()
    private let pinger = FakePinger()

    private func makeMonitor(_ store: some DataStore) -> Monitor {
        Monitor(time: time, pinger: pinger, credentials: MemoryStore(apiKey: "k"), store: store) { [http] _ in http }
    }

    private func configured() throws -> FaultyStore {
        var settings = AppSettings()
        settings.gateway = "192.0.2.1"
        let store = FaultyStore()
        try store.files.write(JSONEncoder().encode(settings), to: "settings.json")
        return store
    }

    private func step(_ monitor: Monitor) async {
        await monitor.pollStep()
        await monitor.legacyStep()
        await monitor.pingStep()
    }

    @Test("Setting the clock back stops nothing")
    func clockSetBack() async throws {
        let monitor = try makeMonitor(configured())
        await step(monitor)
        let sent = http.paths.count
        time.advance(-3600)
        await step(monitor)
        #expect(http.paths.count > sent)
        for _ in 0..<40 {
            time.advance(1)
            await step(monitor)
        }
        #expect(http.paths.count { $0.hasSuffix("/devices") } == 12)
        let mac = try #require(MACAddress("02:00:00:01:00:01"))
        #expect(monitor.model.view(mac, at: time.now)?.status.isStale == false)
    }

    @Test("Setting the clock back neither shortens nor stretches a rate-limit wait")
    func clockSetBackWhilePaused() async throws {
        let monitor = try makeMonitor(configured())
        http.setAnswer { _ in .success(HTTPResponse(status: 429)) }
        await step(monitor)
        time.advance(-3600)
        await step(monitor)
        #expect(monitor.connection == .rateLimited(until: time.now.addingTimeInterval(900)))
        time.advance(899)
        await step(monitor)
        #expect(http.paths.count == 1)
        time.advance(1)
        await step(monitor)
        #expect(http.paths.count == 2)
    }

    @Test("A poll that ends during a rate-limit pause doesn't say Connected")
    func pausedMidPoll() async throws {
        let monitor = try makeMonitor(configured())
        await step(monitor)
        time.advance(5)
        http.holdNext()
        let poll = Task { await monitor.pollStep() }
        while !http.isHolding { await Task.yield() }
        http.setAnswer { $0.contains("/api/s/") ? .success(HTTPResponse(status: 429)) : smallNetwork($0) }
        await monitor.legacyStep()
        http.release()
        await poll.value
        #expect(monitor.connection == .rateLimited(until: time.now.addingTimeInterval(900)))
    }

    @Test("Settings that could not be read are set aside before anything replaces them")
    func readError() {
        let store = FaultyStore(unreadable: "settings.json")
        let original = Data(#"{"gateway": "192.0.2.1"}"#.utf8)
        store.files.write(original, to: "settings.json")
        let monitor = makeMonitor(store)
        #expect(store.files.read("settings.json") == original)
        monitor.change { $0.hidesOffline = true }
        #expect(store.files.read("settings.json.unreadable") == original)
        #expect(store.files.read("settings.json") != original)
    }

    @Test("Settings with a bad entry keep the rest, and the original is kept too")
    func badEntry() {
        let store = FaultyStore()
        let original = Data(#"{"offlineDays": 7, "filters": [{"name": "a", "text": "b"}, {"name": "c"}]}"#.utf8)
        store.files.write(original, to: "settings.json")
        let monitor = makeMonitor(store)
        #expect(monitor.settings.filters.count == 1)
        #expect(monitor.storageProblem?.contains("settings.json") == true)
        #expect(store.files.read("settings.json.unreadable") == original)
        #expect(makeMonitor(store).storageProblem == nil)
        #expect(makeMonitor(store).settings == monitor.settings)
    }

    @Test("A storage error goes away once the file saves again")
    func errorClears() throws {
        let store = try configured()
        let monitor = makeMonitor(store)
        store.failsWrites.withLock { $0 = true }
        monitor.change { $0.offlineDays = 5 }
        #expect(monitor.storageProblem != nil)
        store.failsWrites.withLock { $0 = false }
        monitor.change { $0.offlineDays = 6 }
        #expect(monitor.storageProblem == nil)
    }

    @Test("A forgotten switch is gone after a restart")
    func forget() async throws {
        let store = try configured()
        let monitor = makeMonitor(store)
        await step(monitor)
        let mac = try #require(MACAddress("02:00:00:01:00:01"))
        monitor.change { $0[device: mac].name = "Rack" }
        let gatewayOnly = #"{"data": [{"id": "a", "macAddress": "02:00:00:01:00:00", "model": "UDM", "state": "ONLINE"}]}"#
        http.setAnswer { path in
            path.hasSuffix("/devices") ? .success(HTTPResponse(status: 200, body: Data(gatewayOnly.utf8))) : smallNetwork(path)
        }
        time.advance(5)
        await step(monitor)
        monitor.forget(mac)
        let restarted = makeMonitor(store)
        #expect(restarted.model.known[mac] == nil)
        #expect(restarted.settings.devices.isEmpty)
        #expect(restarted.model.known.count == 2)
    }

    @Test("Setting a file aside twice keeps both copies")
    func setAsideTwice() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("net-monitor-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = FolderStore(folder: folder)
        try files.setAside("a.json")
        for text in ["1", "2"] {
            try files.write(Data(text.utf8), to: "a.json")
            try files.setAside("a.json")
        }
        #expect(try files.read("a.json.unreadable") == Data("1".utf8))
        #expect(try files.read("a.json.unreadable-2") == Data("2".utf8))
    }

    @Test("Nothing is pinged until the gateway answers: at launch, while it is out of reach, or after waking")
    func pingsOnlyAtHome() async throws {
        let store = try configured()
        let first = makeMonitor(store)
        await step(first)
        first.stop()
        #expect(pinger.asked.count == 1)

        // launched, and later woken, on a network where the gateway doesn't answer
        http.setAnswer { _ in .failure(.unreachable("offline")) }
        let monitor = makeMonitor(store)
        #expect(monitor.model.known.count == 3)
        await monitor.pingStep()
        for _ in 0..<30 {
            time.advance(1)
            await step(monitor)
        }
        #expect(pinger.asked.count == 1)

        http.setAnswer(smallNetwork)
        time.advance(60)
        await step(monitor)
        #expect(monitor.connection == .connected)
        #expect(pinger.asked.count == 2)

        monitor.setAsleep(true)
        time.advance(3600)
        monitor.setAsleep(false)
        await monitor.pingStep()
        #expect(pinger.asked.count == 2)
        await step(monitor)
        #expect(pinger.asked.count == 3)
    }

    @Test("A real ping gets a real reply")
    func ping() async {
        let replies = await ICMPPinger().ping(["127.0.0.1", "not an address"], timeout: 2)
        #expect(Array(replies.keys) == ["127.0.0.1"])
    }
}
