import Foundation
import NetMonCore

/// The gateway's address as the user typed it: a host name or IPv4 address, with an optional port.
public struct GatewayAddress: Equatable, Sendable {
    public let host: String
    public let port: Int?

    public init?(_ text: String) {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasPrefix("https://") { text.removeFirst("https://".count) }
        if text.hasSuffix("/") { text.removeLast() }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard (1...2).contains(parts.count), let host = parts.first, !host.isEmpty, host.count <= 253,
              host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") })
        else { return nil }
        var port: Int?
        if parts.count == 2 {
            guard let number = Int(parts[1]), (1...65535).contains(number) else { return nil }
            port = number
        }
        self.host = host
        self.port = port
    }

    public var text: String { port.map { "\(host):\($0)" } ?? host }
}

/// The one way to reach UniFi. It refuses every request that is not a GET for a UniFi Network path
/// before anything is sent, and it is the only type that attaches the API key.
public struct UniFiTransport: Sendable {
    static let pathPrefix = "/proxy/network/"
    static let timeout: TimeInterval = 10

    private let gateway: GatewayAddress
    private let apiKey: String
    private let http: any HTTPClient

    public init(gateway: GatewayAddress, apiKey: String, http: any HTTPClient) {
        self.gateway = gateway
        self.apiKey = apiKey
        self.http = http
    }

    public func send(_ method: String = "GET", _ path: String, query: [String: String] = [:]) async throws(UniFiError) -> Data {
        guard method == "GET" else { throw .methodRefused(method) }
        guard path.hasPrefix(Self.pathPrefix), !path.contains(".."), !path.contains("?"), !path.contains("#") else { throw .pathRefused }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = gateway.host
        parts.port = gateway.port
        parts.path = path
        if !query.isEmpty { parts.queryItems = query.sorted { $0.key < $1.key }.map(URLQueryItem.init) }
        guard let url = parts.url else { throw .pathRefused }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: Self.timeout)
        request.httpMethod = "GET"
        request.setValue(apiKey, forHTTPHeaderField: "X-API-KEY")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let response = try await http.send(request)
        switch response.status {
        case 200: return response.body
        case 401, 403: throw .refused
        case 429: throw .rateLimited(retryAfter: response.retryAfter)
        default: throw .badStatus(response.status)
        }
    }
}
