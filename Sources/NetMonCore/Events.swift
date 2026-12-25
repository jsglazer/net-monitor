import Foundation

public struct NetworkEvent: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: Codable, Equatable, Sendable {
        case down, up, left, joined, newDevice, gatewayLost, gatewayRestored
        case changedIP(from: String, to: String)
    }

    public var id: Int
    public var at: Date
    public var kind: Kind
    public var mac: MACAddress?
    /// The device's name when it happened.
    public var name: String

    public init(id: Int = 0, at: Date, kind: Kind, mac: MACAddress?, name: String) {
        self.id = id
        self.at = at
        self.kind = kind
        self.mac = mac
        self.name = name
    }

    public var text: String {
        switch kind {
        case .down: "\(name) down"
        case .up: "\(name) up"
        case .left: "\(name) left"
        case .joined: "\(name) joined"
        case .newDevice: "\(name) is new"
        case .gatewayLost: "Lost contact with the gateway"
        case .gatewayRestored: "Contact with the gateway restored"
        case .changedIP(let from, let to): "\(name) changed IP: \(from) → \(to)"
        }
    }
}

/// The newest entries, oldest first.
public struct EventLog: Codable, Equatable, Sendable {
    public static let capacity = 5000

    public private(set) var entries: [NetworkEvent] = []
    private var nextID = 1

    public init() {}

    public mutating func append(_ event: NetworkEvent) {
        var event = event
        event.id = nextID
        nextID += 1
        entries.append(event)
        if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
    }
}

/// Turns polls into changes: a device has changed only after two consecutive polls agree (D8).
public struct EventDetector: Equatable, Sendable {
    static let pollsToConfirm = 2
    /// After an outage, a restarted gateway lists clients only as they reconnect, so for this long a
    /// missing device is not reported. Otherwise one outage would log a "left" for every client.
    static let settleTime: Double = 120

    public struct Change: Equatable, Sendable {
        public var mac: MACAddress
        public var isOnline: Bool
        /// When the change was first seen.
        public var at: Date
    }

    public enum Contact: Equatable, Sendable { case lost(at: Date), restored(at: Date) }

    private struct Pending: Equatable, Sendable {
        var isOnline: Bool
        var count: Int
        var firstSeen: Date
    }

    private var confirmed: [MACAddress: Bool] = [:]
    private var pending: [MACAddress: Pending] = [:]
    private var hasContact = false
    private var isLost = false
    private var failures = 0
    private var firstFailure: Date?
    private var settlesAt: Date?

    public init() {}

    /// Launch or wake: the next poll only sets the baseline.
    public mutating func reset() { self = EventDetector() }

    /// A new device is already reported as new, so its first sighting is not also "joined".
    public mutating func setBaseline(_ mac: MACAddress, isOnline: Bool) { confirmed[mac] = isOnline }

    mutating func forget(_ mac: MACAddress) {
        confirmed[mac] = nil
        pending[mac] = nil
    }

    public mutating func observe(_ online: [MACAddress: Bool], at now: Date) -> [Change] {
        let isSettling = settlesAt.map { now < $0 } ?? false
        var changes: [Change] = []
        for (mac, isOnline) in online.sorted(by: { $0.key < $1.key }) {
            guard let current = confirmed[mac] else {
                confirmed[mac] = isOnline
                continue
            }
            guard isOnline != current, isOnline || !isSettling else {
                pending[mac] = nil
                continue
            }
            var candidate = pending[mac] ?? Pending(isOnline: isOnline, count: 0, firstSeen: now)
            candidate.count += 1
            if candidate.count >= Self.pollsToConfirm {
                confirmed[mac] = isOnline
                pending[mac] = nil
                changes.append(Change(mac: mac, isOnline: isOnline, at: candidate.firstSeen))
            } else {
                pending[mac] = candidate
            }
        }
        return changes
    }

    public mutating func pollSucceeded(at now: Date) -> Contact? {
        failures = 0
        firstFailure = nil
        hasContact = true
        guard isLost else { return nil }
        isLost = false
        settlesAt = now.addingTimeInterval(Self.settleTime)
        return .restored(at: now)
    }

    /// A failed poll says nothing about any device; two in a row are one "gateway lost".
    public mutating func pollFailed(at now: Date) -> Contact? {
        pending = [:]
        guard hasContact, !isLost else { return nil }
        failures += 1
        let first = firstFailure ?? now
        firstFailure = first
        guard failures >= Self.pollsToConfirm else { return nil }
        isLost = true
        return .lost(at: first)
    }
}
