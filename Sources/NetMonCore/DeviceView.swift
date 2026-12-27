import Foundation

/// How long a device has been up or connected. The two are never mixed: UniFi's client "uptime" is
/// the time since the client connected, not since it booted.
public struct UptimeReading: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case sinceBoot, sinceConnected

        public var title: String {
            switch self {
            case .sinceBoot: "Uptime"
            case .sinceConnected: "Connected for"
            }
        }
    }

    public var kind: Kind
    public var seconds: Double
}

/// Everything the interface shows about one device at one moment.
public struct DeviceView: Equatable, Sendable, Identifiable {
    public var mac: MACAddress
    public var name: String
    public var ip: String?
    public var role: DeviceRole
    public var isInfrastructure: Bool
    public var isAlwaysOn: Bool
    public var status: DisplayStatus
    public var rates: RateReading
    public var uptime: UptimeReading?
    /// `40 s ago` when the status is stale.
    public var staleAge: String?

    public var id: MACAddress { mac }

    /// One word for the status, so colour is never the only signal.
    public var statusText: String {
        switch status.health {
        case .up: "up"
        case .down: "down"
        case .away: "away"
        case .disagree: status.delta == .silentToPing ? "no ping" : "ping only"
        case .unknown: "unknown"
        }
    }

    /// The second line on the map: anything out of the ordinary, then the rates.
    var mapText: String {
        let state = staleAge ?? (status.health == .up ? nil : statusText)
        let traffic: String? = switch rates {
        case .unavailable: nil
        case .available(let rates, let origin):
            "↓\(Format.compactRate(rates.down)) ↑\(Format.compactRate(rates.up))" + (origin == .port ? " port" : "")
        }
        return [state, traffic].compactMap(\.self).joined(separator: " ")
    }

    public var rateText: String {
        switch rates {
        case .unavailable: "no rate"
        case .available(let rates, let origin):
            "↓\(Format.rate(rates.down)) ↑\(Format.rate(rates.up))" + (origin == .port ? " (port rate)" : "")
        }
    }
}

public struct InfoRow: Equatable, Sendable, Identifiable {
    public var label: String
    public var value: String
    /// Source or age, in quieter text.
    public var note: String?
    public var id: String { label }

    init(_ label: String, _ value: String, note: String? = nil) {
        self.label = label
        self.value = value
        self.note = note
    }
}

public extension NetworkModel {
    func view(_ mac: MACAddress, at now: Date) -> DeviceView? {
        view(mac, occupancy: portOccupancy(), at: now)
    }

    internal func view(_ mac: MACAddress, occupancy: [Uplink: Int], at now: Date) -> DeviceView? {
        guard let device = known[mac] else { return nil }
        let live = live[mac] ?? Live()
        let isStale = live.unifi.map { self.isStale($0.at, at: now) } ?? false
        let alwaysOn = isAlwaysOn(mac)
        return DeviceView(
            mac: mac, name: name(mac), ip: ip(mac), role: device.role,
            isInfrastructure: isInfrastructure(mac), isAlwaysOn: alwaysOn,
            status: .evaluate(
                unifi: live.unifi?.value, ping: live.comparablePing, hasAnsweredPing: device.hasAnsweredPing,
                isAlwaysOn: alwaysOn, isStale: isStale
            ),
            rates: rateReading(mac, occupancy: occupancy, at: now),
            uptime: uptime(device, live, isStale: isStale, at: now),
            staleAge: isStale ? live.unifi.map { Format.age(now.timeIntervalSince($0.at)) } : nil
        )
    }

    private func uptime(_ device: KnownDevice, _ live: Live, isStale: Bool, at now: Date) -> UptimeReading? {
        guard live.unifi?.value == .online, let since = live.since else { return nil }
        // a stale device may have restarted since, so its clock stops at the last good reading
        let end = isStale ? (live.unifi?.at ?? now) : now
        let kind: UptimeReading.Kind = device.role.isHub ? .sinceBoot : .sinceConnected
        // whole seconds, so that nothing counts as changed between them
        return UptimeReading(kind: kind, seconds: max(0, end.timeIntervalSince(since.value)).rounded(.down))
    }

    /// The Info pane. UniFi's status and the app's ping are separate rows (§4).
    func info(_ mac: MACAddress, at now: Date) -> [InfoRow] {
        guard let device = known[mac], let view = view(mac, at: now) else { return [] }
        let live = live[mac] ?? Live()
        var rows = [InfoRow("IP", view.ip ?? "unknown"), InfoRow("MAC", mac.description)]
        rows.append(InfoRow("Type", [device.role.title, device.model].compactMap(\.self).joined(separator: ", ")))
        if device.role != .gateway, let network = device.network { rows.append(InfoRow("Network", network)) }
        if let hostname = device.hostname, hostname != view.name { rows.append(InfoRow("Hostname", hostname)) }
        if let link = device.uplink, link.value.parent != mac {
            let port = link.value.port.map { ", port \($0)" } ?? ""
            let isOld = isStale(link.at, at: now)
            rows.append(InfoRow(
                "Attached to", name(link.value.parent) + port + (link.value.isWireless ? " (Wi-Fi)" : ""),
                note: isOld ? "last known, \(Format.age(now.timeIntervalSince(link.at)))" : nil
            ))
        } else if device.role != .gateway {
            rows.append(InfoRow("Attached to", "unknown"))
        }
        rows.append(InfoRow(
            "UniFi says", live.unifi?.value.title ?? "Not read yet",
            note: live.unifi.map { (isStale($0.at, at: now) ? "stale, " : "") + Format.age(now.timeIntervalSince($0.at)) }
        ))
        rows.append(pingRow(device, live.ping, at: now))
        if live.unifi?.value == .online {
            let kind: UptimeReading.Kind = device.role.isHub ? .sinceBoot : .sinceConnected
            let note = view.uptime != nil && view.status.isStale ? "as of the last reading" : nil
            rows.append(InfoRow(kind.title, view.uptime.map { Format.duration($0.seconds) } ?? "unavailable", note: note))
            rows += rateRows(view.rates)
        } else if let lastSeen = device.lastSeen {
            rows.append(InfoRow("Last seen", Format.age(now.timeIntervalSince(lastSeen))))
        }
        return rows
    }

    private func pingRow(_ device: KnownDevice, _ ping: PingRecord, at now: Date) -> InfoRow {
        let age = ping.lastReply.map { "last reply " + Format.age(now.timeIntervalSince($0)) }
        switch ping.reading {
        case .untested: return InfoRow("Ping", ping.lastTried == nil ? "Not tried yet" : "Waiting for a reply")
        case .answering: return InfoRow("Ping", ping.latency.map(Format.milliseconds) ?? "Answers", note: age)
        case .notAnswering:
            return InfoRow("Ping", device.hasAnsweredPing ? "Not answering" : "Never answered", note: age)
        }
    }

    private func rateRows(_ reading: RateReading) -> [InfoRow] {
        switch reading {
        case .unavailable: return [InfoRow("Bandwidth", "unavailable")]
        case .available(let rates, let origin):
            let note = origin == .port ? "port rate" : nil
            return [InfoRow("Down", Format.rate(rates.down), note: note), InfoRow("Up", Format.rate(rates.up), note: note)]
        }
    }
}
