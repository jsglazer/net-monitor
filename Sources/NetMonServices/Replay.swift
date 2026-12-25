import Foundation
import NetMonCore

/// Replay mode: the app runs from the bundled sample network, with no gateway, Keychain or files.
public enum Replay {
    public static let gateway = "192.0.2.1"
    static let key = "sample-key"

    /// Its clock starts at the moment the sample was made for, so ages and uptimes look right.
    @MainActor
    public static func makeMonitor(time base: any TimeSource) throws -> Monitor {
        let network = try SampleNetwork(time: ReplayTime(base: base))
        let store = MemoryStore(apiKey: key)
        var settings = AppSettings()
        settings.gateway = gateway
        try store.write(JSONEncoder().encode(settings), to: "settings.json")
        return Monitor(time: network.time, pinger: network, credentials: store, store: store) { _ in network }
    }
}

struct ReplayTime: TimeSource {
    /// Matches `EPOCH` in scripts/make-sample-network.py.
    static let epoch = Date(timeIntervalSince1970: 1_766_664_000)

    private let base: any TimeSource
    private let started: Date

    init(base: any TimeSource) {
        self.base = base
        started = base.now
    }

    var now: Date { Self.epoch.addingTimeInterval(elapsed) }
    var elapsed: Double { base.now.timeIntervalSince(started) }
    func sleep(seconds: Double) async throws { try await base.sleep(seconds: seconds) }
}

/// Answers requests and pings from the files in Replay/Sample.
struct SampleNetwork: HTTPClient, Pinger {
    /// A device going away or coming back some seconds in.
    struct Step: Decodable {
        var after: Double
        var mac: String
        var online: Bool
    }

    let time: ReplayTime
    private let files: [String: Data]
    private let steps: [Step]
    private let answering: [String: String]

    init(time: ReplayTime) throws {
        self.time = time
        guard let folder = Bundle.module.url(forResource: "Sample", withExtension: nil) else { throw CocoaError(.fileNoSuchFile) }
        func file(_ name: String) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(name + ".json")) }
        files = try [
            "/v1/sites": file("official-sites"), "/devices": file("official-devices"), "/clients": file("official-clients"),
            "/stat/device": file("legacy-devices"), "/stat/sta": file("legacy-clients"), "/rest/user": file("legacy-users")
        ]
        steps = try JSONDecoder().decode([Step].self, from: file("steps"))
        answering = try JSONDecoder().decode([String: String].self, from: file("answers-ping"))
    }

    func cancelAll() {}

    func send(_ request: URLRequest) async throws(UniFiError) -> HTTPResponse {
        let path = request.url?.path ?? ""
        guard let data = files.first(where: { path.hasSuffix($0.key) })?.value else { return HTTPResponse(status: 404) }
        do { return try HTTPResponse(status: 200, body: played(data, path: path)) } catch { throw .unreadable }
    }

    func ping(_ addresses: [String], timeout _: Double) async -> [String: Double] {
        let gone = offline
        var replies: [String: Double] = [:]
        for address in addresses {
            guard let mac = answering[address], !gone.contains(mac) else { continue }
            replies[address] = 0.001 + Double(IPv4.sortKey(address) % 9) / 1000
        }
        return replies
    }

    /// The devices the script has taken offline by now.
    private var offline: Set<String> {
        steps.filter { $0.after <= time.elapsed }.reduce(into: []) { gone, step in
            if step.online { gone.remove(step.mac) } else { gone.insert(step.mac) }
        }
    }

    /// Applies the script and makes the rates move.
    private func played(_ data: Data, path: String) throws -> Data {
        guard var body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var rows = body["data"] as? [[String: Any]] else { return data }
        let gone = offline
        func isGone(_ row: [String: Any]) -> Bool { gone.contains((row["macAddress"] ?? row["mac"]) as? String ?? "") }
        if path.hasSuffix("/clients") || path.hasSuffix("/stat/sta") {
            rows.removeAll(where: isGone)
            if body["totalCount"] != nil { body["totalCount"] = rows.count }
        } else if path.hasSuffix("/devices") {
            rows = rows.map { isGone($0) ? $0.merging(["state": "OFFLINE"]) { $1 } : $0 }
        }
        body["data"] = path.contains("/stat/") ? rows.enumerated().map { Self.vary($1, phase: Double($0), at: time.elapsed) } : rows
        return try JSONSerialization.data(withJSONObject: body)
    }

    private static func vary(_ row: [String: Any], phase: Double, at elapsed: Double) -> [String: Any] {
        row.mapValues { $0 }.merging(row.filter { $0.key.hasSuffix("bytes-r") }.compactMapValues { value in
            (value as? Double).map { $0 * (1 + 0.6 * sin(elapsed / 7 + phase)) }
        }) { $1 }
    }
}
