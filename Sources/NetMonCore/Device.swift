import Foundation

/// Where a value came from. Every value the app shows carries its source and time.
public enum DataSource: String, Codable, Sendable {
    case official = "UniFi API"
    case legacy = "UniFi legacy API"
    case ping
}

/// A value with its source and the time it was read.
public struct Sourced<Value> {
    public var value: Value
    public var source: DataSource
    public var at: Date

    public init(_ value: Value, _ source: DataSource, at: Date) {
        self.value = value
        self.source = source
        self.at = at
    }
}

extension Sourced: Sendable where Value: Sendable {}
extension Sourced: Equatable where Value: Equatable {}
extension Sourced: Codable where Value: Codable {}

/// Bytes per second from the device's own side: down is what it receives, up is what it sends.
public struct Rates: Equatable, Sendable {
    public var down: Double
    public var up: Double

    public init(down: Double, up: Double) {
        self.down = down
        self.up = up
    }
}

public enum DeviceRole: String, Codable, Sendable {
    case gateway, networkSwitch, accessPoint, client

    /// Gateways, switches and access points: the devices others attach to.
    public var isHub: Bool { self != .client }

    public var title: String {
        switch self {
        case .gateway: "Gateway"
        case .networkSwitch: "Switch"
        case .accessPoint: "Access point"
        case .client: "Client"
        }
    }

    private static let gatewayTypes: Set<String> = ["ugw", "udm", "uxg", "ucg", "udr"]
    private static let gatewayModels = ["UDM", "UXG", "UCG", "UDR", "USG", "UDW", "DREAM", "CLOUD GATEWAY", "GATEWAY"]

    /// The legacy `type` decides when known; the official API has no gateway flag, so its model name does.
    static func infer(legacyType: String?, features: [String], model: String?, current: DeviceRole?) -> DeviceRole {
        switch legacyType?.lowercased() {
        case let type? where gatewayTypes.contains(type): return .gateway
        case "usw": return .networkSwitch
        case "uap": return .accessPoint
        default: break
        }
        if let current, current.isHub { return current }
        let name = model?.uppercased() ?? ""
        if gatewayModels.contains(where: name.contains) { return .gateway }
        return features.contains("accessPoint") && !features.contains("switching") ? .accessPoint : .networkSwitch
    }
}

/// Where a device is attached.
public struct Uplink: Codable, Hashable, Sendable {
    public var parent: MACAddress
    public var port: Int?
    public var isWireless: Bool

    public init(parent: MACAddress, port: Int? = nil, isWireless: Bool = false) {
        self.parent = parent
        self.port = port
        self.isWireless = isWireless
    }
}

/// What the app remembers about a device between launches.
public struct KnownDevice: Codable, Equatable, Sendable {
    public let mac: MACAddress
    public var role: DeviceRole
    public var name: String?
    public var hostname: String?
    public var model: String?
    public var ip: String?
    /// The last known link, kept with its age when the legacy API stops answering (D4).
    public var uplink: Sourced<Uplink>?
    /// The name of the network it is on, or was last on.
    public var network: String?
    public var lastSeen: Date?
    /// Set when the device is first seen (D6); the user's own choice is in `DeviceOverride`.
    public var isAlwaysOnByDefault: Bool
    public var hasAnsweredPing: Bool

    public init(mac: MACAddress, role: DeviceRole, isAlwaysOnByDefault: Bool = false) {
        self.mac = mac
        self.role = role
        self.isAlwaysOnByDefault = isAlwaysOnByDefault
        hasAnsweredPing = false
    }
}

/// What UniFi says about a device.
public enum UniFiStatus: Equatable, Sendable {
    case online
    case offline
    /// Adopting, updating and similar: neither up nor down.
    case busy(String)

    static func official(_ state: String?) -> UniFiStatus? {
        switch state?.uppercased() {
        case nil: nil
        case "ONLINE": .online
        case "OFFLINE", "CONNECTION_INTERRUPTED", "ISOLATED": .offline
        case let other?: .busy(other.replacingOccurrences(of: "_", with: " ").capitalized)
        }
    }

    public var title: String {
        switch self {
        case .online: "Online"
        case .offline: "Offline"
        case .busy(let label): label
        }
    }
}

/// The app's own ping record for one device in this session.
public struct PingRecord: Equatable, Sendable {
    public static let missesBeforeSilent = 3

    public var misses = 0
    public var lastTried: Date?
    public var lastReply: Date?
    /// Seconds for the last reply's round trip.
    public var latency: Double?

    public init() {}

    public var reading: PingReading {
        if misses >= Self.missesBeforeSilent { return .notAnswering }
        return lastReply == nil ? .untested : .answering
    }
}

public enum PingReading: Equatable, Sendable, CaseIterable {
    case untested, answering, notAnswering
}
