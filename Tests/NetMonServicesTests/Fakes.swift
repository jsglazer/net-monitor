import Foundation
import NetMonCore
@testable import NetMonServices
import Synchronization

let start = Date(timeIntervalSince1970: 1_766_664_000)

/// Time moves only when a test moves it.
final class FakeTime: TimeSource {
    private let current = Mutex(start)
    var now: Date { current.withLock { $0 } }
    func advance(_ seconds: Double) { current.withLock { $0 += seconds } }
    func sleep(seconds _: Double) async throws { try await Task.sleep(for: .seconds(3600)) }
}

/// Records every request and answers with whatever the test chose.
final class FakeHTTP: HTTPClient {
    typealias Answer = @Sendable (String) -> Result<HTTPResponse, UniFiError>

    private struct State {
        var requests: [URLRequest] = []
        var active = 0
        var mostActive = 0
        var answer: Answer
        var holdsNext = false
        var gate: CheckedContinuation<Void, Never>?
    }

    private let state: Mutex<State>

    init(_ answer: @escaping Answer = smallNetwork) { state = Mutex(State(answer: answer)) }

    var requests: [URLRequest] { state.withLock { $0.requests } }
    var paths: [String] { requests.compactMap { $0.url?.path } }
    var mostActive: Int { state.withLock { $0.mostActive } }
    var isHolding: Bool { state.withLock { $0.gate != nil } }

    func setAnswer(_ answer: @escaping Answer) { state.withLock { $0.answer = answer } }

    /// The next request waits until `release()`.
    func holdNext() { state.withLock { $0.holdsNext = true } }

    func release() {
        let gate = state.withLock { state in
            let gate = state.gate
            state.gate = nil
            return gate
        }
        gate?.resume()
    }

    func cancelAll() {}

    func send(_ request: URLRequest) async throws(UniFiError) -> HTTPResponse {
        let holds = state.withLock { state in
            state.requests.append(request)
            state.active += 1
            state.mostActive = max(state.mostActive, state.active)
            let holds = state.holdsNext
            state.holdsNext = false
            return holds
        }
        if holds { await withCheckedContinuation { gate in state.withLock { $0.gate = gate } } }
        let answer = state.withLock { state in
            state.active -= 1
            return state.answer
        }
        return try answer(request.url?.path ?? "").get()
    }
}

/// Every address answers.
final class FakePinger: Pinger {
    private let log = Mutex<[[String]]>([])
    var asked: [[String]] { log.withLock { $0 } }

    func ping(_ addresses: [String], timeout _: Double) async -> [String: Double] {
        log.withLock { $0.append(addresses.sorted()) }
        return Dictionary(addresses.map { ($0, 0.002) }, uniquingKeysWith: { first, _ in first })
    }
}

/// A gateway, one switch and one client.
@Sendable func smallNetwork(_ path: String) -> Result<HTTPResponse, UniFiError> {
    let bodies = [
        "/v1/sites": #"{"data": [{"id": "s", "internalReference": "default"}]}"#,
        "/devices": """
        {"totalCount": 2, "data": [
         {"id": "a", "macAddress": "02:00:00:01:00:00", "ipAddress": "192.0.2.1", "name": "Gateway", "model": "UDM", "state": "ONLINE"},
         {"id": "b", "macAddress": "02:00:00:01:00:01", "ipAddress": "192.0.2.2", "name": "SW01", "model": "USW", "state": "ONLINE"}]}
        """,
        "/clients": """
        {"totalCount": 1, "data": [{"macAddress": "02:00:00:02:00:01", "ipAddress": "198.51.100.1", "name": "desktop", "uplinkDeviceId": "b"}]}
        """,
        "/stat/device": """
        {"data": [{"mac": "02:00:00:01:00:01", "type": "usw", "uplink": {"uplink_mac": "02:00:00:01:00:00", "uplink_remote_port": 1}}]}
        """,
        "/stat/sta": #"{"data": [{"mac": "02:00:00:02:00:01", "is_wired": true, "sw_mac": "02:00:00:01:00:01", "sw_port": 3}]}"#
    ]
    let body = bodies.first { path.hasSuffix($0.key) }?.value ?? #"{"data": []}"#
    return .success(HTTPResponse(status: 200, body: Data(body.utf8)))
}
