import Foundation
import NetMonCore
import Observation

/// Runs the polls and pings and keeps the model. Each `…Step` does whatever is due at the injected
/// clock's time and returns, so tests drive it without waiting.
@MainActor
@Observable
public final class Monitor {
    public enum Connection: Equatable, Sendable {
        /// No gateway address or no key.
        case notConfigured
        case connecting
        case connected
        case lost(String)
        case refused
        case rateLimited(until: Date)
        /// Waiting for the user to compare and approve this fingerprint.
        case certificateUnapproved(String)
        case certificateChanged(String)
    }

    /// Whether the legacy API answers. Without it there is no bandwidth and links are the last known.
    public enum LegacyState: Equatable, Sendable { case unknown, working, failing, refused }

    static let pingTimeout: Double = 2
    static let tick: Double = 0.5
    static let saveInterval: Double = 60

    public private(set) var model: NetworkModel
    public private(set) var connection = Connection.notConfigured
    public private(set) var legacyState = LegacyState.unknown
    /// A problem reading or writing the app's own files or the Keychain.
    public private(set) var storageProblem: String?
    /// The selected device is pinged as often as infrastructure.
    public var selection: MACAddress?

    public var settings: AppSettings { model.settings }
    public var now: Date { time.now }

    @ObservationIgnored private(set) var official = PollPolicy(interval: PollPolicy.visibleInterval)
    @ObservationIgnored private(set) var legacy = PollPolicy(interval: PollPolicy.visibleInterval)
    @ObservationIgnored private(set) var remembered = PollPolicy(interval: PollPolicy.rememberedInterval)

    @ObservationIgnored private let time: any TimeSource
    @ObservationIgnored private let pinger: any Pinger
    @ObservationIgnored private let credentials: any CredentialStore
    @ObservationIgnored private let store: any DataStore
    @ObservationIgnored private let makeHTTP: @Sendable (_ approvedCertificate: String?) -> any HTTPClient

    @ObservationIgnored private var http: (any HTTPClient)?
    @ObservationIgnored private var client: UniFiClient?
    @ObservationIgnored private var site: OfficialSite?
    /// Goes up when the connection is replaced; answers from an older one are dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var isAsleep = false
    @ObservationIgnored private var isPinging = false
    @ObservationIgnored private var isLegacyPolling = false
    @ObservationIgnored private var loops: [Task<Void, Never>] = []
    @ObservationIgnored private var savedAt: Date
    @ObservationIgnored private var savedLayoutRevision = 0
    @ObservationIgnored private var savedEventID: Int?

    public init(
        time: any TimeSource, pinger: any Pinger, credentials: any CredentialStore, store: any DataStore,
        makeHTTP: @escaping @Sendable (_ approvedCertificate: String?) -> any HTTPClient
    ) {
        self.time = time
        self.pinger = pinger
        self.credentials = credentials
        self.store = store
        self.makeHTTP = makeHTTP
        savedAt = time.now
        var problems: [String] = []
        func load<Value: Decodable>(_ name: File, _ empty: Value) -> Value {
            do {
                guard let data = try store.read(name.rawValue) else { return empty }
                if let value = try? Self.decoder.decode(Value.self, from: data) { return value }
                try store.setAside(name.rawValue)
                problems.append("\(name.rawValue) could not be read and was set aside")
            } catch {
                problems.append("\(name.rawValue): \(error.localizedDescription)")
            }
            return empty
        }
        model = NetworkModel(
            known: load(.devices, []), log: load(.events, EventLog()),
            layout: load(.layout, MapLayout()), settings: load(.settings, AppSettings())
        )
        storageProblem = problems.isEmpty ? nil : problems.joined(separator: "; ")
        model.rebuildTopology(at: time.now)
        connect()
    }

    // MARK: Running

    public func start() {
        guard loops.isEmpty else { return }
        loops = [loop { await $0.pollStep() }, loop { await $0.legacyStep() }, loop { await $0.pingStep() }]
    }

    public func stop() {
        loops.forEach { $0.cancel() }
        loops = []
        http?.cancelAll()
        save()
    }

    private func loop(_ step: @escaping @MainActor (Monitor) async -> Void) -> Task<Void, Never> {
        Task { [weak self, time] in
            while !Task.isCancelled {
                guard let self else { return }
                await step(self)
                try? await time.sleep(seconds: Self.tick)
            }
        }
    }

    public func setVisible(_ isVisible: Bool) {
        let interval = isVisible ? PollPolicy.visibleInterval : PollPolicy.hiddenInterval
        official.setInterval(interval)
        legacy.setInterval(interval)
        model.staleAfter = official.staleAfter
    }

    /// Nothing is polled or pinged while the Mac sleeps, and the first poll after it is a baseline.
    public func setAsleep(_ isAsleep: Bool) {
        guard isAsleep != self.isAsleep else { return }
        self.isAsleep = isAsleep
        generation += 1
        if isAsleep {
            http?.cancelAll()
            save()
        } else {
            model.resetBaseline()
            official.pollSoon()
            legacy.pollSoon()
        }
    }

    // MARK: What the user can do

    /// Saves the gateway and, if given, a new key, then connects.
    public func configure(gateway: GatewayAddress, apiKey: String?) {
        if let apiKey {
            do {
                try credentials.setAPIKey(apiKey)
            } catch {
                storageProblem = error.localizedDescription
                return
            }
        }
        change { settings in
            // another gateway has another certificate
            if settings.gateway != gateway.text { settings.approvedCertificate = nil }
            settings.gateway = gateway.text
        }
        connect()
    }

    public func forgetKey() {
        do { try credentials.setAPIKey(nil) } catch { storageProblem = error.localizedDescription }
        connect()
    }

    /// Accepts the certificate now on screen, and only that one.
    public func approveCertificate(_ fingerprint: String) {
        guard connection == .certificateUnapproved(fingerprint) || connection == .certificateChanged(fingerprint) else { return }
        change { $0.approvedCertificate = fingerprint }
        connect()
    }

    /// Tries again after a refusal or a failure. A rate-limit wait still runs to its end.
    public func retry() { connect() }

    public func change(_ edit: (inout AppSettings) -> Void) {
        var settings = model.settings
        edit(&settings)
        guard settings != model.settings else { return }
        model.update(settings, at: time.now)
        write(settings, to: .settings)
    }

    public func tidy() {
        model.tidy()
        save()
    }

    /// - Parameter isFinal: false while the drag is still going on; nothing is written until it ends.
    public func move(_ mac: MACAddress, to origin: CGPoint, isFinal: Bool = true) {
        model.move(mac, to: origin)
        guard isFinal else { return }
        write(model.settings, to: .settings)
        write(model.layout, to: .layout)
    }

    private func connect() {
        generation += 1
        http?.cancelAll()
        http = nil
        client = nil
        site = nil
        legacyState = .unknown
        official.userActed()
        legacy.userActed()
        remembered.userActed()
        var key: String?
        do { key = try credentials.apiKey() } catch { storageProblem = error.localizedDescription }
        guard let gateway = settings.gateway.flatMap(GatewayAddress.init), let key, !key.isEmpty else {
            connection = .notConfigured
            return
        }
        let http = makeHTTP(settings.approvedCertificate)
        self.http = http
        client = UniFiClient(transport: UniFiTransport(gateway: gateway, apiKey: key, http: http))
        if let until = official.notBefore, until > time.now { connection = .rateLimited(until: until) } else { connection = .connecting }
    }

    // MARK: Steps

    /// Polls the official API if it is due. Overlapping calls return at once.
    public func pollStep() async {
        guard !isAsleep, let client, official.begin(at: time.now) else { return }
        let generation = generation
        var problem: UniFiError?
        // a refusal or certificate problem ends the poll; any other error fails only its own part
        func attempt<Value>(_ request: () async throws(UniFiError) -> Value) async -> Value? {
            guard problem.map(Self.isFinal) != true, generation == self.generation else { return nil }
            do { return try await request() } catch {
                problem = error
                return nil
            }
        }
        if site == nil {
            let found = await attempt { () async throws(UniFiError) in try await client.site() }
            if generation == self.generation { site = found }
        }
        var devices: RowSet<OfficialDeviceRow>?
        var clients: RowSet<OfficialClientRow>?
        if let site {
            devices = await attempt { () async throws(UniFiError) in try await client.devices(site) }
            clients = await attempt { () async throws(UniFiError) in try await client.clients(site) }
        }
        guard generation == self.generation else { return official.abandon() }

        let now = time.now
        if let problem, Self.isFinal(problem) || (devices == nil && clients == nil) { return fail(problem, at: now) }
        official.finish(.success, at: now)
        connection = .connected
        model.applyOfficial(devices: devices, clients: clients, at: now)
        // the first map waits for the links, which only the legacy API knows
        if legacyState != .unknown || model.layoutRevision > 0 { model.rebuildTopology(at: now) }
        saveWhatChanged(at: now)
    }

    private func fail(_ problem: UniFiError, at now: Date) {
        official.finish(Self.outcome(problem), at: now)
        switch problem {
        case .refused: connection = .refused
        case .rateLimited:
            let until = official.notBefore ?? now
            legacy.hold(until: until)
            remembered.hold(until: until)
            connection = .rateLimited(until: until)
        case .certificateUnapproved(let fingerprint): connection = .certificateUnapproved(fingerprint)
        case .certificateChanged(let fingerprint): connection = .certificateChanged(fingerprint)
        default:
            connection = .lost(Self.describe(problem))
            model.pollFailed(at: now)
        }
        saveWhatChanged(at: now)
    }

    /// Polls the legacy API if it is due. Its failures never touch the official side (D4).
    public func legacyStep() async {
        guard !isAsleep, !isLegacyPolling, connection == .connected, let client, let site, legacy.begin(at: time.now) else { return }
        isLegacyPolling = true
        defer { isLegacyPolling = false }
        let generation = generation
        do throws(UniFiError) {
            let devices = try await client.legacyDevices(site)
            let clients = try await client.legacyClients(site)
            guard generation == self.generation else { return legacy.abandon() }
            legacy.finish(.success, at: time.now)
            model.applyLegacy(devices: devices, clients: clients, at: time.now)
            legacyState = .working
        } catch {
            guard generation == self.generation else { return legacy.abandon() }
            legacy.finish(Self.outcome(error), at: time.now)
            legacyState = error == .refused ? .refused : .failing
            holdAll(after: error)
        }
        if legacyState == .working, remembered.begin(at: time.now) {
            do throws(UniFiError) {
                let clients = try await client.rememberedClients(site)
                guard generation == self.generation else { return remembered.abandon() }
                remembered.finish(.success, at: time.now)
                model.applyRemembered(clients, at: time.now)
            } catch {
                guard generation == self.generation else { return remembered.abandon() }
                remembered.finish(Self.outcome(error), at: time.now)
                holdAll(after: error)
            }
        }
        model.rebuildTopology(at: time.now)
        saveWhatChanged(at: time.now)
    }

    /// A rate limit on either API pauses both.
    private func holdAll(after error: UniFiError) {
        guard case .rateLimited = error, let until = [legacy.notBefore, remembered.notBefore].compactMap(\.self).max() else { return }
        official.hold(until: until)
        legacy.hold(until: until)
        remembered.hold(until: until)
        connection = .rateLimited(until: until)
    }

    /// Pings whatever is due.
    public func pingStep() async {
        switch connection {
        // on an unknown network these addresses may belong to someone else's devices
        case .notConfigured, .certificateUnapproved, .certificateChanged: return
        default: break
        }
        guard !isAsleep, !isPinging else { return }
        let targets = PingPlan.due(model.pingTargets(selected: selection), at: time.now)
        guard !targets.isEmpty else { return }
        isPinging = true
        defer { isPinging = false }
        let generation = generation
        let replies = await pinger.ping(targets.map(\.ip), timeout: Self.pingTimeout)
        guard generation == self.generation else { return }
        // a device that changed address meanwhile keeps its clean record
        let current = targets.filter { model.ip($0.mac) == $0.ip }
        model.applyPing(Dictionary(uniqueKeysWithValues: current.map { ($0.mac, replies[$0.ip]) }), at: time.now)
    }

    private static func isFinal(_ error: UniFiError) -> Bool { outcome(error) != .failure }

    private static func outcome(_ error: UniFiError) -> PollPolicy.Outcome {
        switch error {
        case .refused, .noKey: .refused
        case .certificateUnapproved, .certificateChanged: .certificate
        case .rateLimited(let retryAfter): .rateLimited(retryAfter: retryAfter)
        case .methodRefused, .pathRefused, .badStatus, .unreadable, .unreachable: .failure
        }
    }

    private static func describe(_ error: UniFiError) -> String {
        switch error {
        case .badStatus(let status): "The gateway answered with HTTP \(status)"
        case .unreadable: "The gateway's answer could not be read"
        case .unreachable(let reason): reason
        default: "The request was refused"
        }
    }

    // MARK: Files

    private enum File: String {
        case settings = "settings.json", devices = "devices.json", events = "events.json", layout = "layout.json"
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Writes events and layout when they change, and devices once a minute.
    private func saveWhatChanged(at now: Date) {
        if model.log.entries.last?.id != savedEventID {
            savedEventID = model.log.entries.last?.id
            write(model.log, to: .events)
        }
        if model.layoutRevision != savedLayoutRevision {
            savedLayoutRevision = model.layoutRevision
            write(model.layout, to: .layout)
        }
        if now.timeIntervalSince(savedAt) >= Self.saveInterval { saveDevices(at: now) }
    }

    private func saveDevices(at now: Date) {
        savedAt = now
        write(model.known.values.sorted { $0.mac < $1.mac }, to: .devices)
    }

    public func save() {
        saveWhatChanged(at: time.now)
        saveDevices(at: time.now)
    }

    private func write(_ value: some Encodable, to file: File) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        do { try store.write(encoder.encode(value), to: file.rawValue) } catch {
            storageProblem = "\(file.rawValue): \(error.localizedDescription)"
        }
    }
}
