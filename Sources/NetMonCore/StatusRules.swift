import Foundation

/// The colour a device shows (D6).
public enum Health: Equatable, Sendable {
    /// Green.
    case up
    /// Red: an always-on device that is down.
    case down
    /// Grey: any other device that is away.
    case away
    /// Amber: UniFi and ping disagree.
    case disagree
    /// Nothing is known yet, or UniFi reports a passing state such as an update.
    case unknown
}

/// How UniFi's status and the app's own ping differ.
public enum StatusDelta: Equatable, Sendable {
    case none
    /// UniFi says online, but a device that used to answer pings does not.
    case silentToPing
    /// UniFi says offline, but the device answers pings.
    case answersPingOnly
}

public struct DisplayStatus: Equatable, Sendable {
    public var health: Health
    public var delta: StatusDelta
    /// The value is old: show it with its age, and never as a new failure.
    public var isStale: Bool

    public init(health: Health, delta: StatusDelta = .none, isStale: Bool = false) {
        self.health = health
        self.delta = delta
        self.isStale = isStale
    }

    public static func evaluate(
        unifi: UniFiStatus?, ping: PingReading, hasAnsweredPing: Bool, isAlwaysOn: Bool, isStale: Bool
    ) -> DisplayStatus {
        guard let unifi else { return DisplayStatus(health: .unknown) }
        switch unifi {
        case .busy:
            return DisplayStatus(health: .unknown, isStale: isStale)
        case .online:
            // stale data can't be compared with a fresh ping, so it keeps its last colour
            if !isStale, ping == .notAnswering, hasAnsweredPing {
                return DisplayStatus(health: .disagree, delta: .silentToPing)
            }
            return DisplayStatus(health: .up, isStale: isStale)
        case .offline:
            if !isStale, ping == .answering { return DisplayStatus(health: .disagree, delta: .answersPingOnly) }
            return DisplayStatus(health: isAlwaysOn ? .down : .away, isStale: isStale)
        }
    }
}
