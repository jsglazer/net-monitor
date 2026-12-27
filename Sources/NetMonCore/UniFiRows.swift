import Foundation

// Tolerant decoding of both UniFi APIs. The legacy API is undocumented, so a field that is missing,
// null, renamed or of another type becomes nil and never fails the row; a row without a MAC is skipped.

/// The rows of one response, with enough detail to know whether "not listed" means "not connected".
public struct RowSet<Row: Sendable>: Sendable {
    public var rows: [Row]
    /// Rows that were present but had no usable identity.
    public var skipped: Int
    /// The server's own count, where the API gives one.
    public var totalCount: Int?

    public init(rows: [Row], skipped: Int = 0, totalCount: Int? = nil) {
        self.rows = rows
        self.skipped = skipped
        self.totalCount = totalCount
    }

    /// False when some rows are missing, so a device's absence proves nothing.
    public var isComplete: Bool { skipped == 0 && rows.count >= (totalCount ?? 0) }
}

public enum UniFiDecodingError: Error, Equatable {
    /// The response has no `data` list, or none of its rows could be read.
    case unrecognised
}

public struct OfficialSite: Decodable, Equatable, Sendable {
    public let id: String
    public let internalReference: String?
}

public struct OfficialDeviceRow: Equatable, Sendable {
    public var mac: MACAddress
    public var id: String?
    public var name: String?
    public var ip: String?
    public var model: String?
    public var state: String?
    public var features: [String]
}

public struct OfficialClientRow: Equatable, Sendable {
    public var mac: MACAddress
    public var name: String?
    public var ip: String?
    public var connectedAt: Date?
    public var uplinkDeviceID: String?
}

public struct LegacyUplink: Equatable, Sendable {
    public var mac: MACAddress?
    public var remotePort: Int?
    public var isWireless: Bool
    /// From this device's own side: rx is its download, tx its upload.
    public var rates: Rates?
}

public struct LegacyPort: Equatable, Sendable {
    public var index: Int
    public var name: String?
    /// From the attached device's side: the switch's tx is that device's download.
    public var rates: Rates?
}

public struct LegacyDeviceRow: Equatable, Sendable {
    public var mac: MACAddress
    public var type: String?
    public var name: String?
    public var model: String?
    /// Seconds since the device booted.
    public var uptime: Double?
    public var uplink: LegacyUplink?
    public var ports: [LegacyPort]
    /// The name of the network it is on, such as `IoT`.
    public var network: String?
}

public struct LegacyClientRow: Equatable, Sendable {
    public var mac: MACAddress
    public var name: String?
    public var hostname: String?
    public var isWired: Bool?
    public var parent: MACAddress?
    public var port: Int?
    /// Seconds since the client connected, not since it booted.
    public var connectedFor: Double?
    /// From the client's side. Absent for many wired clients.
    public var rates: Rates?
    public var network: String?
}

public struct RememberedClientRow: Equatable, Sendable {
    public var mac: MACAddress
    public var name: String?
    public var hostname: String?
    public var ip: String?
    public var isWired: Bool?
    public var lastSeen: Date?
    public var parent: MACAddress?
    public var port: Int?
    public var network: String?
}

public enum UniFiDecoder {
    public static func sites(_ data: Data) throws -> [OfficialSite] {
        try decode(OfficialSite.self, data).rows
    }

    public static func officialDevices(_ data: Data) throws -> RowSet<OfficialDeviceRow> { try decode(OfficialDeviceRow.self, data) }
    public static func officialClients(_ data: Data) throws -> RowSet<OfficialClientRow> { try decode(OfficialClientRow.self, data) }
    public static func legacyDevices(_ data: Data) throws -> RowSet<LegacyDeviceRow> { try decode(LegacyDeviceRow.self, data) }
    public static func legacyClients(_ data: Data) throws -> RowSet<LegacyClientRow> { try decode(LegacyClientRow.self, data) }
    public static func rememberedClients(_ data: Data) throws -> RowSet<RememberedClientRow> { try decode(RememberedClientRow.self, data) }

    private static func decode<Row: Decodable & Sendable>(_: Row.Type, _ data: Data) throws -> RowSet<Row> {
        guard let envelope = try? JSONDecoder().decode(Envelope<Row>.self, from: data) else { throw UniFiDecodingError.unrecognised }
        let rows = envelope.data.compactMap(\.value)
        // every row unreadable means the format changed, not that the network is empty
        if rows.isEmpty, !envelope.data.isEmpty { throw UniFiDecodingError.unrecognised }
        return RowSet(rows: rows, skipped: envelope.data.count - rows.count, totalCount: envelope.totalCount)
    }

    private struct Envelope<Row: Decodable>: Decodable {
        let data: [Lossy<Row>]
        let totalCount: Int?
    }
}

/// Decodes to nil instead of failing the list it is in.
struct Lossy<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
}

private enum Field: String, CodingKey {
    /// official
    case id, name, model, state, features, macAddress, ipAddress, connectedAt, uplinkDeviceId
    // legacy
    case mac, ip, hostname, type, uptime, uplink
    case lastUplink = "last_uplink"
    case portTable = "port_table"
    case uplinkMAC = "uplink_mac"
    case uplinkRemotePort = "uplink_remote_port"
    case portIndex = "port_idx"
    case txRate = "tx_bytes-r"
    case rxRate = "rx_bytes-r"
    case wiredTxRate = "wired-tx_bytes-r"
    case wiredRxRate = "wired-rx_bytes-r"
    case isWired = "is_wired"
    case switchMAC = "sw_mac"
    case switchPort = "sw_port"
    case accessPointMAC = "ap_mac"
    case lastSeen = "last_seen"
    case lastIP = "last_ip"
    case fixedIP = "fixed_ip"
    case lastUplinkMAC = "last_uplink_mac"
    case lastUplinkRemotePort = "last_uplink_remote_port"
    case network
    case connectionNetwork = "connection_network_name"
    case lastConnectionNetwork = "last_connection_network_name"
}

private typealias Fields = KeyedDecodingContainer<Field>

private extension KeyedDecodingContainer where Key == Field {
    /// A non-empty string, or nil.
    func text(_ key: Field) -> String? {
        guard let value = try? decodeIfPresent(String.self, forKey: key) else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// A finite, non-negative number, or nil.
    func number(_ key: Field) -> Double? {
        guard let value = try? decodeIfPresent(Double.self, forKey: key), value.isFinite, value >= 0 else { return nil }
        return value
    }

    func integer(_ key: Field) -> Int? { number(key).flatMap { Int(exactly: $0.rounded()) } }
    func flag(_ key: Field) -> Bool? { try? decodeIfPresent(Bool.self, forKey: key) }
    func mac(_ key: Field) -> MACAddress? { text(key).flatMap(MACAddress.init) }

    func ip(_ key: Field) -> String? { text(key).flatMap { $0 == "0.0.0.0" ? nil : $0 } }

    /// Both directions or nothing: half a reading would show as a false zero.
    func rates(down: Field, up: Field) -> Rates? {
        guard let down = number(down), let up = number(up) else { return nil }
        return Rates(down: down, up: up)
    }

    func requiredMAC(_ key: Field) throws -> MACAddress {
        guard let mac = mac(key) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "No MAC address")
        }
        return mac
    }
}

extension OfficialDeviceRow: Decodable {
    public init(from decoder: any Decoder) throws {
        let fields: Fields = try decoder.container(keyedBy: Field.self)
        mac = try fields.requiredMAC(.macAddress)
        id = fields.text(.id)
        name = fields.text(.name)
        ip = fields.ip(.ipAddress)
        model = fields.text(.model)
        state = fields.text(.state)
        features = (try? fields.decodeIfPresent([String].self, forKey: .features)) ?? []
    }
}

extension OfficialClientRow: Decodable {
    public init(from decoder: any Decoder) throws {
        let fields: Fields = try decoder.container(keyedBy: Field.self)
        mac = try fields.requiredMAC(.macAddress)
        name = fields.text(.name)
        ip = fields.ip(.ipAddress)
        connectedAt = fields.text(.connectedAt).flatMap(Self.date)
        uplinkDeviceID = fields.text(.uplinkDeviceId)
    }

    private static func date(_ text: String) -> Date? {
        (try? Date(text, strategy: .iso8601)) ?? (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }
}

extension LegacyUplink: Decodable {
    public init(from decoder: any Decoder) throws {
        let fields: Fields = try decoder.container(keyedBy: Field.self)
        mac = fields.mac(.uplinkMAC)
        remotePort = fields.integer(.uplinkRemotePort)
        isWireless = fields.text(.type) == "wireless"
        rates = fields.rates(down: .rxRate, up: .txRate)
    }
}

extension LegacyPort: Decodable {
    public init(from decoder: any Decoder) throws {
        let fields: Fields = try decoder.container(keyedBy: Field.self)
        guard let index = fields.integer(.portIndex) else {
            throw DecodingError.dataCorruptedError(forKey: .portIndex, in: fields, debugDescription: "No port number")
        }
        self.index = index
        name = fields.text(.name)
        rates = fields.rates(down: .txRate, up: .rxRate)
    }
}

extension LegacyDeviceRow: Decodable {
    public init(from decoder: any Decoder) throws {
        let fields: Fields = try decoder.container(keyedBy: Field.self)
        mac = try fields.requiredMAC(.mac)
        type = fields.text(.type)
        name = fields.text(.name)
        model = fields.text(.model)
        uptime = fields.number(.uptime)
        // an offline device keeps where it was last attached in `uplink` or `last_uplink`
        let current = (try? fields.decodeIfPresent(LegacyUplink.self, forKey: .uplink)) ?? nil
        let last = (try? fields.decodeIfPresent(LegacyUplink.self, forKey: .lastUplink)) ?? nil
        if var merged = current {
            if merged.mac == nil {
                merged.mac = last?.mac
                merged.remotePort = last?.remotePort
            }
            uplink = merged
        } else {
            uplink = last
        }
        ports = ((try? fields.decodeIfPresent([Lossy<LegacyPort>].self, forKey: .portTable)) ?? []).compactMap(\.value)
        network = fields.text(.connectionNetwork) ?? fields.text(.lastConnectionNetwork)
    }
}

extension LegacyClientRow: Decodable {
    public init(from decoder: any Decoder) throws {
        let fields: Fields = try decoder.container(keyedBy: Field.self)
        mac = try fields.requiredMAC(.mac)
        name = fields.text(.name)
        hostname = fields.text(.hostname)
        isWired = fields.flag(.isWired)
        let onSwitch = isWired ?? (fields.mac(.accessPointMAC) == nil)
        parent = fields.mac(onSwitch ? .switchMAC : .accessPointMAC)
        port = onSwitch ? fields.integer(.switchPort) : nil
        connectedFor = fields.number(.uptime)
        // the switch or AP's tx is the client's download (checked against a known transfer, D10)
        rates = onSwitch ? fields.rates(down: .wiredTxRate, up: .wiredRxRate) : fields.rates(down: .txRate, up: .rxRate)
        network = fields.text(.network) ?? fields.text(.lastConnectionNetwork)
    }
}

extension RememberedClientRow: Decodable {
    public init(from decoder: any Decoder) throws {
        let fields: Fields = try decoder.container(keyedBy: Field.self)
        mac = try fields.requiredMAC(.mac)
        name = fields.text(.name)
        hostname = fields.text(.hostname)
        ip = fields.ip(.lastIP) ?? fields.ip(.fixedIP)
        isWired = fields.flag(.isWired)
        lastSeen = fields.number(.lastSeen).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
        parent = fields.mac(.lastUplinkMAC)
        port = fields.integer(.lastUplinkRemotePort)
        network = fields.text(.lastConnectionNetwork)
    }
}
