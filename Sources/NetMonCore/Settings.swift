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
    case infrastructure, clients, info, events

    public var title: String {
        switch self {
        case .infrastructure: "Infrastructure"
        case .clients: "Clients"
        case .info: "Info"
        case .events: "Event Log"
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
    public var devices: [MACAddress: DeviceOverride] = [:]
    public var filters: [SavedFilter] = []

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case gateway, approvedCertificate, offlineDays, hidesOffline, hiddenPanes, devices, filters
    }

    /// A key that is missing or unreadable keeps its default, so one bad entry never loses the rest.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        gateway = try? values.decodeIfPresent(String.self, forKey: .gateway)
        approvedCertificate = try? values.decodeIfPresent(String.self, forKey: .approvedCertificate)
        let days = (try? values.decodeIfPresent(Int.self, forKey: .offlineDays)) ?? 30
        offlineDays = min(max(days, Self.offlineDayRange.lowerBound), Self.offlineDayRange.upperBound)
        hidesOffline = (try? values.decodeIfPresent(Bool.self, forKey: .hidesOffline)) ?? false
        hiddenPanes = (try? values.decodeIfPresent(Set<Pane>.self, forKey: .hiddenPanes)) ?? []
        devices = (try? values.decodeIfPresent([MACAddress: DeviceOverride].self, forKey: .devices)) ?? [:]
        filters = (try? values.decodeIfPresent([SavedFilter].self, forKey: .filters)) ?? []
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
