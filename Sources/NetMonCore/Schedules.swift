import Foundation

/// Decides when one source may be polled (D2, D5). It never allows two polls at once.
public struct PollPolicy: Equatable, Sendable {
    public static let visibleInterval: Double = 4
    public static let hiddenInterval: Double = 15
    public static let rememberedInterval: Double = 300
    public static let rateLimitWait: Double = 15 * 60
    public static let longestBackoff: Double = 60
    public static let missedPollsBeforeStale = 3

    public enum Stop: Equatable, Sendable {
        /// The key was refused (401 or 403).
        case refused
        /// The gateway's certificate is not the approved one.
        case certificate
    }

    public enum Outcome: Equatable, Sendable {
        case success
        case failure
        case refused
        case certificate
        case rateLimited(retryAfter: Double?)
    }

    public private(set) var interval: Double
    public private(set) var isInFlight = false
    public private(set) var failures = 0
    /// Set until the user acts.
    public private(set) var stop: Stop?
    /// The end of a rate-limit wait. Nothing shortens it, including the user.
    public private(set) var notBefore: Date?
    private var lastStart: Date?

    public init(interval: Double) { self.interval = interval }

    /// How old data may be before it counts as stale: three missed polls.
    public var staleAfter: Double { interval * Double(Self.missedPollsBeforeStale) }

    /// When the next poll is due, or nil while stopped or already polling.
    public var nextDue: Date? {
        guard stop == nil, !isInFlight else { return nil }
        let due = lastStart.map { $0.addingTimeInterval(delay) } ?? .distantPast
        return max(due, notBefore ?? .distantPast)
    }

    private var delay: Double {
        guard failures > 0 else { return interval }
        return max(interval, min(interval * pow(2, Double(min(failures - 1, 10))), Self.longestBackoff))
    }

    public func isDue(at now: Date) -> Bool { nextDue.map { $0 <= now } ?? false }

    public mutating func setInterval(_ interval: Double) { self.interval = interval }

    /// Claims the poll. False means do not poll now.
    public mutating func begin(at now: Date) -> Bool {
        guard isDue(at: now) else { return false }
        isInFlight = true
        lastStart = now
        return true
    }

    public mutating func finish(_ outcome: Outcome, at now: Date) {
        isInFlight = false
        switch outcome {
        case .success: failures = 0
        case .failure: failures += 1
        case .refused: stop = .refused
        case .certificate: stop = .certificate
        case .rateLimited(let retryAfter): hold(until: now.addingTimeInterval(max(retryAfter ?? 0, Self.rateLimitWait)))
        }
    }

    /// Releases a poll whose answer no longer matters, such as one cut off by sleep.
    public mutating func abandon() { isInFlight = false }

    /// No polls before `date`: a rate limit on one source applies to the other as well.
    public mutating func hold(until date: Date) { notBefore = max(date, notBefore ?? date) }

    /// Poll at the next chance, as after waking. It lifts neither a stop nor a rate-limit wait.
    public mutating func pollSoon() {
        failures = 0
        lastStart = nil
    }

    /// The Mac's clock was set back by `seconds`: poll now, and keep what is left of a rate-limit wait.
    public mutating func clockSetBack(by seconds: Double) {
        lastStart = nil
        notBefore = notBefore?.addingTimeInterval(-seconds)
    }

    /// The user changed the key, approved a certificate or asked to try again.
    public mutating func userActed() {
        stop = nil
        pollSoon()
    }
}

/// Which devices are due a ping (D7).
public enum PingPlan {
    public static let closeInterval: Double = 5
    public static let clientInterval: Double = 30

    public struct Target: Equatable, Sendable {
        public var mac: MACAddress
        public var ip: String
        /// Infrastructure, always-on devices and the selected device.
        public var isWatchedClosely: Bool
        public var lastTried: Date?

        public init(mac: MACAddress, ip: String, isWatchedClosely: Bool, lastTried: Date?) {
            self.mac = mac
            self.ip = ip
            self.isWatchedClosely = isWatchedClosely
            self.lastTried = lastTried
        }
    }

    public static func due(_ targets: [Target], at now: Date) -> [Target] {
        targets.filter { target in
            guard let last = target.lastTried else { return true }
            // a time in the future means the clock was set back
            return last > now || now.timeIntervalSince(last) >= (target.isWatchedClosely ? closeInterval : clientInterval)
        }
    }
}
