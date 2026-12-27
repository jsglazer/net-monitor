import CoreGraphics
import Foundation

/// One record per device, merged from both UniFi APIs, the app's own ping and what it remembers.
/// Every change goes through an `apply` or `poll` method that takes the time as an argument.
public struct NetworkModel: Sendable {
    /// What is known about a device in this session only.
    struct Live: Equatable, Sendable {
        var unifi: Sourced<UniFiStatus>?
        /// When infrastructure booted, or when a client connected.
        var since: Sourced<Date>?
        var rates: Sourced<Rates>?
        var ping = PingRecord()
        /// When UniFi first said offline, while it still does.
        var offlineSince: Date?

        /// The ping result to compare with UniFi's status: a reply from before the device went offline
        /// does not contradict it.
        var comparablePing: PingReading {
            if let offlineSince, ping.reading == .answering, (ping.lastReply ?? .distantPast) <= offlineSince { return .untested }
            return ping.reading
        }
    }

    public private(set) var known: [MACAddress: KnownDevice]
    public private(set) var log: EventLog
    public private(set) var topology = Topology([])
    public private(set) var layout: MapLayout
    /// Counts layout runs. A data refresh must not change it.
    public private(set) var layoutRevision = 0
    public private(set) var settings: AppSettings
    /// Older data than this is stale.
    public var staleAfter: Double = PollPolicy.visibleInterval * 3
    /// True from the first failed poll until one succeeds.
    public private(set) var isOutOfContact = false

    private(set) var live: [MACAddress: Live] = [:]
    private var ports: [MACAddress: Sourced<[Int: LegacyPort]>] = [:]
    private var officialIDs: [String: MACAddress] = [:]
    /// Known infrastructure missing from UniFi's latest complete list: removed there, not just offline.
    private var unlistedHubs: Set<MACAddress> = []
    private var detector = EventDetector()

    public init(
        known: [KnownDevice] = [],
        log: EventLog = EventLog(),
        layout: MapLayout = MapLayout(),
        settings: AppSettings = AppSettings()
    ) {
        self.known = Dictionary(known.map { ($0.mac, $0) }, uniquingKeysWith: { first, _ in first })
        self.log = log
        self.layout = layout
        self.settings = settings
    }

    // MARK: Settings

    public mutating func update(_ settings: AppSettings, at now: Date) {
        self.settings = settings
        rebuildTopology(at: now)
    }

    public func isAlwaysOn(_ mac: MACAddress) -> Bool {
        settings[device: mac].alwaysOn ?? known[mac]?.isAlwaysOnByDefault ?? false
    }

    public func isInfrastructure(_ mac: MACAddress) -> Bool {
        known[mac]?.role.isHub == true || settings[device: mac].isInfrastructure == true
    }

    public func name(_ mac: MACAddress) -> String {
        guard let device = known[mac] else { return mac.description }
        return settings[device: mac].name ?? device.name ?? device.hostname ?? device.ip ?? mac.description
    }

    /// The gateway in use. A replaced one is still known, but was seen online longer ago.
    var mainGateway: MACAddress? {
        known.values.filter { $0.role == .gateway }.min { left, right in
            let (leftSeen, rightSeen) = (left.lastSeen ?? .distantPast, right.lastSeen ?? .distantPast)
            return leftSeen == rightSeen ? left.mac < right.mac : leftSeen > rightSeen
        }?.mac
    }

    /// The gateway's own IP may be its internet address, so the address the user entered wins.
    public func ip(_ mac: MACAddress) -> String? {
        guard let device = known[mac] else { return nil }
        if device.role == .gateway, mac == mainGateway, let host = settings.gateway?.split(separator: ":").first.map(String.init),
           IPv4.isValid(host) { return host }
        return device.ip
    }

    // MARK: Polls

    /// Launch or wake: the next poll sets the baseline, and old ping misses mean nothing.
    public mutating func resetBaseline() {
        detector.reset()
        forgetPingMisses()
    }

    /// Applies one poll of the official API, which alone decides status (D4). A nil part failed.
    public mutating func applyOfficial(devices: RowSet<OfficialDeviceRow>?, clients: RowSet<OfficialClientRow>?, at now: Date) {
        guard devices != nil || clients != nil else { return }
        if let contact = detector.pollSucceeded(at: now) {
            record(contact)
            forgetPingMisses()
        }
        isOutOfContact = false
        var online: [MACAddress: Bool] = [:]
        if let devices { applyDevices(devices, at: now, online: &online) }
        if let clients { applyClients(clients, at: now, online: &online) }
        // a reply from an address that has passed to another device was never this device's
        let taken = onlineIPs()
        for (mac, record) in live where record.unifi?.value == .offline && ip(mac).map(taken.contains) == true {
            live[mac]?.ping = PingRecord()
        }
        for change in detector.observe(online, at: now) {
            let alwaysOn = isAlwaysOn(change.mac)
            let kind: NetworkEvent.Kind = change.isOnline ? (alwaysOn ? .up : .joined) : (alwaysOn ? .down : .left)
            record(kind, change.mac, at: change.at)
        }
    }

    /// The gateway could not be reached. No device changes state because of it.
    public mutating func pollFailed(at now: Date) {
        isOutOfContact = true
        if let contact = detector.pollFailed(at: now) { record(contact) }
    }

    private mutating func applyDevices(_ devices: RowSet<OfficialDeviceRow>, at now: Date, online: inout [MACAddress: Bool]) {
        let isFirstRun = !known.values.contains { $0.role.isHub }
        for row in devices.rows {
            let status = UniFiStatus.official(row.state)
            if let id = row.id { officialIDs[id] = row.mac }
            let isNew = known[row.mac] == nil
            var device = known[row.mac] ?? KnownDevice(mac: row.mac, role: .networkSwitch, isAlwaysOnByDefault: status == .online)
            let current = isNew ? nil : device.role
            device.role = .infer(legacyType: nil, features: row.features, model: row.model, current: current)
            device.model = row.model ?? device.model
            device.name = row.name ?? device.name
            if status == .online { device.lastSeen = now }
            // a gateway's own address is its internet side, which changes without meaning anything here
            let sighting = Sighting(
                ip: row.ip, isNew: isNew, isOnline: status != .offline, isSilent: isFirstRun, logsIP: device.role != .gateway
            )
            commit(device, sighting, at: now)
            setStatus(status, for: row.mac, at: now, online: &online)
        }
        let listed = Set(devices.rows.map(\.mac))
        unlistedHubs.subtract(listed)
        if devices.isComplete {
            unlistedHubs = Set(known.values.filter { $0.role.isHub && !listed.contains($0.mac) }.map(\.mac))
            markMissing(listed, hubs: true, at: now, online: &online)
        }
    }

    private mutating func applyClients(_ clients: RowSet<OfficialClientRow>, at now: Date, online: inout [MACAddress: Bool]) {
        let isFirstRun = !known.values.contains { !$0.role.isHub }
        for row in clients.rows where known[row.mac]?.role.isHub != true {
            let isNew = known[row.mac] == nil
            var device = known[row.mac] ?? KnownDevice(mac: row.mac, role: .client)
            device.name = row.name ?? device.name
            device.lastSeen = now
            if let parent = row.uplinkDeviceID.flatMap({ officialIDs[$0] }) {
                // this API gives no port, so a port already known for the same parent is kept
                let old = device.uplink?.value
                let isWireless = known[parent]?.role == .accessPoint
                let link = old?.parent == parent ? old : nil
                device.uplink = Sourced(link ?? Uplink(parent: parent, isWireless: isWireless), .official, at: now)
            }
            commit(device, Sighting(ip: row.ip, isNew: isNew, isOnline: true, isSilent: isFirstRun, logsIP: true), at: now)
            if let connectedAt = row.connectedAt { live[row.mac, default: Live()].since = Sourced(connectedAt, .official, at: now) }
            setStatus(.online, for: row.mac, at: now, online: &online)
        }
        if clients.isComplete { markMissing(Set(clients.rows.map(\.mac)), hubs: false, at: now, online: &online) }
    }

    /// How a device turned up in a poll.
    private struct Sighting {
        var ip: String?
        var isNew: Bool
        var isOnline: Bool
        /// The app's first look at the network: everything is new, so nothing is news.
        var isSilent: Bool
        var logsIP: Bool
    }

    private mutating func commit(_ device: KnownDevice, _ sighting: Sighting, at now: Date) {
        var device = device
        let oldIP = device.ip
        device.ip = sighting.ip ?? oldIP
        known[device.mac] = device
        if sighting.isNew {
            detector.setBaseline(device.mac, isOnline: sighting.isOnline)
            if !sighting.isSilent { record(.newDevice, device.mac, at: now) }
        } else if let ip = sighting.ip, let oldIP, ip != oldIP {
            live[device.mac]?.ping = PingRecord()
            if sighting.logsIP { record(.changedIP(from: oldIP, to: ip), device.mac, at: now) }
        }
    }

    private mutating func setStatus(_ status: UniFiStatus?, for mac: MACAddress, at now: Date, online: inout [MACAddress: Bool]) {
        guard let status else { return }
        live[mac, default: Live()].unifi = Sourced(status, .official, at: now)
        let wentOffline = live[mac]?.offlineSince ?? now
        live[mac]?.offlineSince = status == .offline ? wentOffline : nil
        switch status {
        case .online: online[mac] = true
        case .offline: online[mac] = false
        case .busy: break
        }
        if status != .online {
            live[mac]?.since = nil
            live[mac]?.rates = nil
        }
    }

    /// The API lists only connected clients, so a known one missing from a complete list is offline.
    private mutating func markMissing(_ listed: Set<MACAddress>, hubs: Bool, at now: Date, online: inout [MACAddress: Bool]) {
        for device in known.values where device.role.isHub == hubs && !listed.contains(device.mac) {
            setStatus(.offline, for: device.mac, at: now, online: &online)
        }
    }

    /// Adds links, ports, rates and boot times from the legacy API. It never changes status.
    public mutating func applyLegacy(devices: RowSet<LegacyDeviceRow>?, clients: RowSet<LegacyClientRow>?, at now: Date) {
        for row in devices?.rows ?? [] {
            guard var device = known[row.mac], device.role.isHub else { continue }
            device.role = .infer(legacyType: row.type, features: [], model: nil, current: device.role)
            device.name = device.name ?? row.name
            device.network = row.network ?? device.network
            if let parent = row.uplink?.mac, parent != row.mac {
                let link = Uplink(parent: parent, port: row.uplink?.remotePort, isWireless: row.uplink?.isWireless ?? false)
                // for an offline device UniFi gives the last link, which is as old as the device's last sighting
                if live[row.mac]?.unifi?.value != .offline {
                    device.uplink = Sourced(link, .legacy, at: now)
                } else if device.uplink?.value != link {
                    device.uplink = Sourced(link, .legacy, at: device.lastSeen ?? now)
                }
            }
            known[row.mac] = device
            let isOnline = live[row.mac]?.unifi?.value == .online
            setSince(isOnline ? row.uptime : nil, for: row.mac, at: now)
            live[row.mac, default: Live()].rates = isOnline ? row.uplink?.rates.map { Sourced($0, .legacy, at: now) } : nil
            ports[row.mac] = Sourced(
                Dictionary(row.ports.map { ($0.index, $0) }, uniquingKeysWith: { first, _ in first }),
                .legacy,
                at: now
            )
        }
        for row in clients?.rows ?? [] {
            guard var device = known[row.mac], !device.role.isHub, live[row.mac]?.unifi?.value == .online else { continue }
            device.hostname = row.hostname ?? device.hostname
            device.name = device.name ?? row.name
            device.network = row.network ?? device.network
            if let parent = row.parent {
                device.uplink = Sourced(Uplink(parent: parent, port: row.port, isWireless: row.isWired == false), .legacy, at: now)
            }
            known[row.mac] = device
            if live[row.mac]?.since?.source != .official { setSince(row.connectedFor, for: row.mac, at: now) }
            live[row.mac]?.rates = row.rates.map { Sourced($0, .legacy, at: now) }
        }
    }

    /// `now - uptime` moves by a second between polls, so a small difference keeps the first answer.
    private mutating func setSince(_ uptime: Double?, for mac: MACAddress, at now: Date) {
        guard let uptime else { return }
        var start = now.addingTimeInterval(-uptime)
        if let old = live[mac]?.since?.value, abs(old.timeIntervalSince(start)) < 5 { start = old }
        live[mac, default: Live()].since = Sourced(start, .legacy, at: now)
    }

    /// Adds the clients UniFi remembers, silently: they are not new, only new to this app.
    public mutating func applyRemembered(_ clients: RowSet<RememberedClientRow>, at now: Date) {
        for row in clients.rows where known[row.mac]?.role.isHub != true {
            var device = known[row.mac] ?? KnownDevice(mac: row.mac, role: .client)
            let isOnline = live[row.mac]?.unifi?.value == .online
            device.hostname = row.hostname ?? device.hostname
            device.name = row.name ?? device.name
            if !isOnline {
                device.ip = device.ip ?? row.ip
                device.network = row.network ?? device.network
                device.lastSeen = [device.lastSeen, row.lastSeen].compactMap(\.self).max()
                if let parent = row.parent, device.uplink == nil {
                    let isWireless = row.isWired == false
                    let link = Uplink(parent: parent, port: isWireless ? nil : row.port, isWireless: isWireless)
                    device.uplink = Sourced(link, .legacy, at: row.lastSeen ?? now)
                }
            }
            known[row.mac] = device
        }
    }

    /// Records ping results: seconds for a reply, nil for a miss.
    public mutating func applyPing(_ results: [MACAddress: Double?], at now: Date) {
        for (mac, latency) in results where known[mac] != nil {
            var record = live[mac]?.ping ?? PingRecord()
            record.lastTried = now
            if let latency {
                record.misses = 0
                record.lastReply = now
                record.latency = latency
                known[mac]?.hasAnsweredPing = true
            } else if !isOutOfContact {
                // while this Mac may itself be offline, a miss says nothing about the device
                record.misses += 1
            }
            live[mac, default: Live()].ping = record
        }
    }

    private mutating func forgetPingMisses() {
        for mac in live.keys {
            live[mac]?.ping.misses = 0
            live[mac]?.ping.lastTried = nil
        }
    }

    // MARK: Forgetting

    /// Only infrastructure that UniFi no longer lists: anything else would come back with the next poll.
    public func canForget(_ mac: MACAddress) -> Bool { unlistedHubs.contains(mac) && known[mac] != nil }

    /// Drops a removed device and the user's settings for it. Its past events stay in the log.
    public mutating func forget(_ mac: MACAddress, at now: Date) {
        guard canForget(mac) else { return }
        known[mac] = nil
        live[mac] = nil
        ports[mac] = nil
        officialIDs = officialIDs.filter { $0.value != mac }
        unlistedHubs.remove(mac)
        detector.forget(mac)
        settings.devices[mac] = nil
        rebuildTopology(at: now)
    }

    // MARK: Events

    private mutating func record(_ kind: NetworkEvent.Kind, _ mac: MACAddress, at time: Date) {
        log.append(NetworkEvent(at: time, kind: kind, mac: mac, name: name(mac)))
    }

    private mutating func record(_ contact: EventDetector.Contact) {
        switch contact {
        case .lost(let time): log.append(NetworkEvent(at: time, kind: .gatewayLost, mac: nil, name: "Gateway"))
        case .restored(let time): log.append(NetworkEvent(at: time, kind: .gatewayRestored, mac: nil, name: "Gateway"))
        }
    }

    // MARK: Topology and layout

    /// Infrastructure always shows; a client shows while online or if seen recently enough (D9).
    func isShown(_ device: KnownDevice, at now: Date) -> Bool {
        if isInfrastructure(device.mac) || isAlwaysOn(device.mac) || live[device.mac]?.unifi?.value == .online { return true }
        guard let lastSeen = device.lastSeen else { return false }
        return now.timeIntervalSince(lastSeen) <= Double(settings.offlineDays) * 86400
    }

    /// Call after applying a poll. The layout runs only when the structure has changed.
    public mutating func rebuildTopology(at now: Date) {
        let gateway = mainGateway
        let nodes = known.values.filter { isShown($0, at: now) }.map { device in
            Topology.Node(
                mac: device.mac,
                parent: device.uplink?.value.parent,
                isHub: device.role.isHub,
                isGateway: device.mac == gateway
            )
        }
        let topology = Topology(nodes)
        guard topology != self.topology else { return }
        self.topology = topology
        layout = LayoutEngine.update(topology, previous: layout, saved: settings.savedPositions)
        layoutRevision += 1
    }

    /// The Tidy command.
    ///
    /// - Parameters:
    ///   - aspect: the window's width over its height.
    ///   - movesPlaced: also moves what the user placed by hand, and forgets where that was.
    public mutating func tidy(aspect: CGFloat = LayoutMetrics.aspect, movesPlaced: Bool = false) {
        if movesPlaced {
            for mac in settings.savedPositions.keys { settings[device: mac].position = nil }
        }
        let names = Dictionary(uniqueKeysWithValues: topology.nodes.keys.map { ($0, name($0)) })
        layout = LayoutEngine.tidy(topology, names: names, saved: settings.savedPositions, aspect: aspect)
        layoutRevision += 1
    }

    /// The user dragged a node, and with it the others selected: they stay there from now on.
    public mutating func move(_ mac: MACAddress, with others: Set<MACAddress> = [], to origin: CGPoint) {
        layout = LayoutEngine.move(mac, with: others, to: origin, in: layout, topology: topology, saved: settings.savedPositions)
        for other in others { settings[device: other].position = layout.placements[other]?.origin }
        settings[device: mac].position = origin
    }

    // MARK: Ping targets

    private func onlineIPs() -> Set<String> {
        Set(live.filter { $0.value.unifi?.value == .online }.keys.compactMap(ip))
    }

    public func pingTargets(selected: MACAddress?) -> [PingPlan.Target] {
        let taken = onlineIPs()
        return known.values.sorted { $0.mac < $1.mac }.compactMap { device in
            let live = live[device.mac]
            // one that has just gone offline is watched until it stops answering too
            let isLeaving = live?.offlineSince != nil && live?.ping.reading == .answering
            let isClose = isInfrastructure(device.mac) || isAlwaysOn(device.mac) || device.mac == selected || isLeaving
            guard isClose || live?.unifi?.value == .online, let ip = ip(device.mac), IPv4.isValid(ip) else { return nil }
            // its old address now belongs to an online device, which would answer in its place
            if live?.unifi?.value == .offline, taken.contains(ip) { return nil }
            return PingPlan.Target(mac: device.mac, ip: ip, isWatchedClosely: isClose, lastTried: live?.ping.lastTried)
        }
    }

    // MARK: Reading

    /// A time well in the future means the clock was set back, so the reading's real age is unknown.
    func isStale(_ time: Date, at now: Date) -> Bool { abs(now.timeIntervalSince(time)) > staleAfter }

    /// How many online devices hang off each switch port.
    func portOccupancy() -> [Uplink: Int] {
        var counts: [Uplink: Int] = [:]
        for device in known.values where live[device.mac]?.unifi?.value == .online {
            guard let link = device.uplink?.value, link.port != nil, !link.isWireless else { continue }
            counts[link, default: 0] += 1
        }
        return counts
    }

    func rateReading(_ mac: MACAddress, occupancy: [Uplink: Int], at now: Date) -> RateReading {
        guard let device = known[mac], let live = live[mac], live.unifi?.value == .online else { return .unavailable }
        if let rates = live.rates { return isStale(rates.at, at: now) ? .unavailable : .available(rates.value, .device) }
        // the port's rate stands in only when nothing else shares the port (D10)
        guard !device.role.isHub, let link = device.uplink?.value, let port = link.port, occupancy[link] == 1,
              let table = ports[link.parent], !isStale(table.at, at: now), let rates = table.value[port]?.rates
        else { return .unavailable }
        return .available(rates, .port)
    }
}

/// Bandwidth, or the fact that there is none to show. Never zero for "unknown".
public enum RateReading: Equatable, Sendable {
    public enum Origin: Equatable, Sendable { case device, port }
    case unavailable
    case available(Rates, Origin)
}

public enum IPv4 {
    public static func isValid(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { part in
            (1...3).contains(part.count) && part.allSatisfy { $0.isASCII && $0.isNumber } && (Int(part) ?? 256) < 256
        }
    }

    /// Orders addresses by number, so .9 comes before .10.
    public static func sortKey(_ text: String?) -> Int {
        guard let text, isValid(text) else { return .max }
        return text.split(separator: ".").reduce(0) { $0 * 256 + (Int($1) ?? 0) }
    }
}
