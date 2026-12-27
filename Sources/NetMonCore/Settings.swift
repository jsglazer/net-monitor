import CoreGraphics
import Foundation

/// The user's own choices for one device.
public struct DeviceOverride: Codable, Equatable, Sendable {
    public var name: String?
    public var alwaysOn: Bool?
    public var isInfrastructure: Bool?
    /// Where the user dragged the device on the map.
    public var position: CGPoint?

    public init(name: String? = nil, alwaysOn: Bool? = nil, isInfrastructure: Bool? = nil, position: CGPoint? = nil) {
        self.name = name
        self.alwaysOn = alwaysOn
        self.isInfrastructure = isInfrastructure
        self.position = position
    }

    /// A field that can't be read is left unset, and the others are kept.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try? values.decodeIfPresent(String.self, forKey: .name)
        alwaysOn = try? values.decodeIfPresent(Bool.self, forKey: .alwaysOn)
        isInfrastructure = try? values.decodeIfPresent(Bool.self, forKey: .isInfrastructure)
        position = try? values.decodeIfPresent(CGPoint.self, forKey: .position)
    }

    public var isEmpty: Bool { self == DeviceOverride() }
}

public struct SavedFilter: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    public var text: String
    public var id: String { name }

    public init(name: String, text: String) {
        self.name = name
        self.text = text
    }
}

public enum Pane: String, Codable, CaseIterable, Sendable {
    case networks, infrastructure, clients, info, events

    public var title: String {
        switch self {
        case .networks: "Networks"
        case .infrastructure: "Infrastructure"
        case .clients: "Clients"
        case .info: "Info"
        case .events: "Event Log"
        }
    }
}

/// What choosing a switch or access point shows.
public enum HubReach: String, Codable, CaseIterable, Sendable {
    /// Only what is attached to it.
    case direct
    /// Also everything attached to the infrastructure below it.
    case downstream

    public var title: String {
        switch self {
        case .direct: "Directly Connected"
        case .downstream: "Everything Below"
        }
    }
}

/// Everything the user can set, except the API key (Keychain) and the style (DevStyle).
public struct AppSettings: Codable, Equatable, Sendable {
    public static let offlineDayRange = 1...3650

    public var gateway: String?
    /// SHA-256 of the certificate the user approved, as lower-case hex.
    public var approvedCertificate: String?
    public var offlineDays = 30
    public var hidesOffline = false
    public var hiddenPanes: Set<Pane> = []
    public var hubReach = HubReach.direct
    public var devices: [MACAddress: DeviceOverride] = [:]
    public var filters: [SavedFilter] = []

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case gateway, approvedCertificate, offlineDays, hidesOffline, hiddenPanes, hubReach, devices, filters
    }

    /// A key that is missing or unreadable keeps its default, so one bad entry never loses the rest.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        gateway = try? values.decodeIfPresent(String.self, forKey: .gateway)
        approvedCertificate = try? values.decodeIfPresent(String.self, forKey: .approvedCertificate)
        let days = (try? values.decodeIfPresent(Int.self, forKey: .offlineDays)) ?? 30
        offlineDays = min(max(days, Self.offlineDayRange.lowerBound), Self.offlineDayRange.upperBound)
        hidesOffline = (try? values.decodeIfPresent(Bool.self, forKey: .hidesOffline)) ?? false
        hiddenPanes = Set(((try? values.decodeIfPresent([Lossy<Pane>].self, forKey: .hiddenPanes)) ?? []).compactMap(\.value))
        hubReach = (try? values.decodeIfPresent(HubReach.self, forKey: .hubReach)) ?? .direct
        filters = ((try? values.decodeIfPresent([Lossy<SavedFilter>].self, forKey: .filters)) ?? []).compactMap(\.value)
        for (key, entry) in (try? values.decodeIfPresent([String: Lossy<DeviceOverride>].self, forKey: .devices)) ?? [:] {
            if let mac = MACAddress(key), let value = entry.value { devices[mac] = value }
        }
    }

    /// False when `data`, which these settings were read from, has something they lost.
    public func holdsEverything(in data: Data) -> Bool {
        guard let original = try? JSONSerialization.jsonObject(with: data), let encoded = try? JSONEncoder().encode(self),
              let kept = try? JSONSerialization.jsonObject(with: encoded) else { return false }
        return Self.holds(kept, original)
    }

    private static func holds(_ kept: Any?, _ original: Any) -> Bool {
        switch original {
        case is NSNull: return true
        case let original as [String: Any]:
            let kept = kept as? [String: Any]
            // an entry with nothing in it is not saved
            return original.allSatisfy { key, value in (value as? [String: Any])?.isEmpty == true || holds(kept?[key], value) }
        case let original as [Any]:
            guard let kept = kept as? [Any] else { return false }
            return original.allSatisfy { value in kept.contains { holds($0, value) } }
        default: return (kept as? NSObject) == (original as? NSObject)
        }
    }

    public subscript(device mac: MACAddress) -> DeviceOverride {
        get { devices[mac] ?? DeviceOverride() }
        set { devices[mac] = newValue.isEmpty ? nil : newValue }
    }

    public var savedPositions: [MACAddress: CGPoint] { devices.compactMapValues(\.position) }

    /// Adds a filter, or replaces the one with the same name.
    public mutating func save(_ filter: SavedFilter) {
        if let index = filters.firstIndex(where: { $0.name == filter.name }) {
            filters[index] = filter
        } else {
            filters.append(filter)
        }
    }
}
