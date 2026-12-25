import Foundation

/// The one filter field's language (D12).
public enum Filter: Equatable, Sendable {
    public enum Comparison: String, Sendable, CaseIterable {
        /// two-character operators first, so `<=` is not read as `<`
        case atMost = "<=", atLeast = ">=", under = "<", over = ">"

        func holds(_ value: Double, _ limit: Double) -> Bool {
            switch self {
            case .atMost: value <= limit
            case .atLeast: value >= limit
            case .under: value < limit
            case .over: value > limit
            }
        }
    }

    case none
    case on([String])
    case path(String)
    case uptime(Comparison, Double)
    case text(String)
    /// Recognised, but incomplete or wrong. It matches nothing and dims nothing.
    case invalid(String)

    public init(_ input: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            self = .none
            return
        }
        let parts = text.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        let rest = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
        let lowered = text.lowercased()
        if parts[0].lowercased() == "on", !rest.isEmpty {
            let names = rest.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            self = names.isEmpty ? .invalid("Name a switch or access point, as in: on SW02") : .on(names)
        } else if parts[0].lowercased() == "path", !rest.isEmpty {
            self = .path(rest)
        } else if lowered.hasPrefix("uptime"), let comparison = Self.comparison(String(lowered.dropFirst("uptime".count))) {
            self = comparison
        } else {
            self = .text(text)
        }
    }

    public var isActive: Bool {
        switch self {
        case .none, .invalid: false
        default: true
        }
    }

    /// Nil when the text after "uptime" is not a comparison at all, so it is searched as plain text.
    private static func comparison(_ text: String) -> Filter? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let comparison = Comparison.allCases.first(where: { trimmed.hasPrefix($0.rawValue) }) else { return nil }
        let limit = trimmed.dropFirst(comparison.rawValue.count).trimmingCharacters(in: .whitespaces)
        guard let seconds = seconds(limit) else { return .invalid("Give a time as h:mm:ss, as in: uptime < 0:05:00") }
        return .uptime(comparison, seconds)
    }

    /// `h:mm:ss`, `d:hh:mm:ss`, or a number with a unit: `90s`, `5m`, `2h`, `3d`.
    static func seconds(_ text: String) -> Double? {
        let units: [Character: Double] = ["s": 1, "m": 60, "h": 3600, "d": 86400]
        if let last = text.last, let unit = units[last] {
            guard let count = Int(text.dropLast()), count >= 0 else { return nil }
            return Double(count) * unit
        }
        let fields = text.split(separator: ":", omittingEmptySubsequences: false).map { $0.allSatisfy(\.isNumber) ? Int($0) : nil }
        let numbers = fields.compactMap(\.self)
        guard numbers.count == fields.count, (3...4).contains(numbers.count) else { return nil }
        let clock = numbers.suffix(3).map(Double.init)
        guard clock[1] < 60, clock[2] < 60 else { return nil }
        let days = numbers.count == 4 ? Double(numbers[0]) : 0
        return days * 86400 + clock[0] * 3600 + clock[1] * 60 + clock[2]
    }
}

/// The parts of a device a filter can look at.
public struct FilterSubject: Equatable, Sendable {
    public var mac: MACAddress
    /// The user's name, UniFi's name and the hostname.
    public var names: [String]
    public var ip: String?
    /// Seconds up (infrastructure) or connected (clients). Nil while offline or unknown.
    public var uptime: Double?

    public init(mac: MACAddress, names: [String], ip: String? = nil, uptime: Double? = nil) {
        self.mac = mac
        self.names = names
        self.ip = ip
        self.uptime = uptime
    }

    /// An exact name, hostname (with or without `.local`), IP or MAC in any format.
    func isExactly(_ query: String) -> Bool {
        let wanted = Self.plain(query)
        return names.contains { Self.plain($0) == wanted } || ip == wanted || MACAddress(query) == mac
    }

    /// The query appears in a name, the IP or the MAC.
    func contains(_ query: String) -> Bool {
        let wanted = Self.plain(query)
        guard !wanted.isEmpty else { return false }
        if names.contains(where: { $0.lowercased().contains(wanted) }) || ip?.contains(wanted) == true { return true }
        return Self.partialMAC(query).map(mac.digits.contains) ?? false
    }

    private static func plain(_ text: String) -> String {
        let lowered = text.trimmingCharacters(in: .whitespaces).lowercased()
        return lowered.hasSuffix(".local") ? String(lowered.dropLast(".local".count)) : lowered
    }

    /// Part of a MAC, such as `aa:bb`: hex pairs with separators, so that plain words aren't read as hex.
    private static func partialMAC(_ query: String) -> String? {
        let lowered = query.lowercased()
        if let whole = MACAddress(lowered) { return whole.digits }
        let digits = lowered.filter { $0 != ":" && $0 != "-" }
        guard digits.count >= 4, digits.count < lowered.count, digits.allSatisfy(\.isHexDigit) else { return nil }
        return digits
    }
}

public struct FilterResult: Equatable, Sendable {
    public var isActive: Bool
    public var matches: Set<MACAddress>
    /// The matches and everything on their way back to the gateway: what stays at full strength.
    public var lit: Set<MACAddress>
    /// What to tell the user when the filter is wrong or finds nothing.
    public var message: String?

    public static let inactive = FilterResult(isActive: false, matches: [], lit: [], message: nil)

    public func isDimmed(_ mac: MACAddress) -> Bool { isActive && !lit.contains(mac) }
}

public extension Filter {
    func evaluate(_ subjects: [FilterSubject], in topology: Topology) -> FilterResult {
        var matches: Set<MACAddress> = []
        var message: String?
        switch self {
        case .none:
            return .inactive
        case .invalid(let reason):
            return FilterResult(isActive: false, matches: [], lit: [], message: reason)
        case .on(let names):
            let hubs = subjects.filter { topology.isHub($0.mac) }
            let found = names.map { name in (name, Self.find(name, in: hubs)) }
            let unknown = found.filter(\.1.isEmpty).map(\.0)
            if !unknown.isEmpty { message = "No switch or access point named \(unknown.joined(separator: ", "))" }
            matches = topology.clients(ofAny: Set(found.flatMap(\.1)))
        case .path(let name):
            for target in Self.find(name, in: subjects) { matches.formUnion(topology.path(to: target)?.nodes ?? []) }
        case .uptime(let comparison, let limit):
            matches = Set(subjects.filter { $0.uptime.map { comparison.holds($0, limit) } ?? false }.map(\.mac))
        case .text(let query):
            matches = Set(subjects.filter { $0.contains(query) }.map(\.mac))
        }
        let known = Set(subjects.map(\.mac))
        matches.formIntersection(known)
        let lit = matches.reduce(into: matches) { $0.formUnion(topology.path(to: $1)?.nodes ?? []) }
        if matches.isEmpty, message == nil { message = "No matches" }
        return FilterResult(isActive: true, matches: matches, lit: lit, message: message)
    }

    /// Exact matches win, so `SW02` never also selects `SW02-Attic`.
    private static func find(_ query: String, in subjects: [FilterSubject]) -> [MACAddress] {
        let exact = subjects.filter { $0.isExactly(query) }
        return (exact.isEmpty ? subjects.filter { $0.contains(query) } : exact).map(\.mac)
    }
}
