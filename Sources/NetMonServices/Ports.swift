import Foundation
import NetMonCore

// The outside world, behind protocols. Everything is passed in; there are no shared instances.

/// The only source of the current time.
public protocol TimeSource: Sendable {
    var now: Date { get }
    /// Throws when cancelled.
    func sleep(seconds: Double) async throws
}

public struct SystemTime: TimeSource {
    public init() {}
    public var now: Date { Date() }
    public func sleep(seconds: Double) async throws { try await Task.sleep(for: .seconds(max(0, seconds))) }
}

public struct HTTPResponse: Equatable, Sendable {
    public var status: Int
    public var body: Data
    public var retryAfter: Double?

    public init(status: Int, body: Data = Data(), retryAfter: Double? = nil) {
        self.status = status
        self.body = body
        self.retryAfter = retryAfter
    }
}

/// Sends a request that `UniFiTransport` has already checked.
public protocol HTTPClient: Sendable {
    func send(_ request: URLRequest) async throws(UniFiError) -> HTTPResponse
    /// Ends requests that are under way, as when the Mac goes to sleep or the settings change.
    func cancelAll()
}

public protocol Pinger: Sendable {
    /// Pings every address once and returns the round-trip time, in seconds, of those that answer.
    func ping(_ addresses: [String], timeout: Double) async -> [String: Double]
}

/// Holds the API key.
public protocol CredentialStore: Sendable {
    func apiKey() throws -> String?
    func setAPIKey(_ key: String?) throws
}

/// Named JSON files.
public protocol DataStore: Sendable {
    func read(_ name: String) throws -> Data?
    func write(_ data: Data, to name: String) throws
    /// Moves an unreadable file aside so it is never overwritten, keeping earlier ones. No file is no error.
    func setAside(_ name: String) throws
}

public enum UniFiError: Error, Equatable, Sendable {
    /// The transport allows only GET; nothing was sent.
    case methodRefused(String)
    /// Not a UniFi Network path; nothing was sent.
    case pathRefused
    case noKey
    /// The gateway presented this certificate and none is approved yet. The key was not sent.
    case certificateUnapproved(String)
    /// The certificate differs from the approved one. The key was not sent.
    case certificateChanged(String)
    /// 401 or 403.
    case refused
    case rateLimited(retryAfter: Double?)
    case badStatus(Int)
    case unreadable
    case unreachable(String)
}
