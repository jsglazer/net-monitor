import Foundation
import NetMonCore
@testable import NetMonServices
import Testing

@Suite("Transport")
struct TransportTests {
    private let http = FakeHTTP()

    private func transport(_ address: String = "192.0.2.1", key: String = "k") throws -> UniFiTransport {
        try UniFiTransport(gateway: #require(GatewayAddress(address)), apiKey: key, http: http)
    }

    @Test("Anything but a GET is refused before it is sent, including the login POST (D2)", arguments: [
        ("POST", "/api/auth/login"), ("POST", "/proxy/network/api/s/default/cmd/devmgr"), ("PUT", "/proxy/network/api/s/default/rest/user"),
        ("DELETE", "/proxy/network/integration/v1/sites"), ("PATCH", "/proxy/network/x"), ("HEAD", "/proxy/network/x"),
        ("OPTIONS", "/proxy/network/x"), ("get", "/proxy/network/x"), ("", "/proxy/network/x")
    ])
    func refusesMethod(method: String, path: String) async throws {
        let transport = try transport()
        await #expect(throws: UniFiError.methodRefused(method)) { try await transport.send(method, path) }
        #expect(http.requests.isEmpty)
    }

    @Test("Only UniFi Network paths are allowed", arguments: [
        "/", "/api/auth/login", "/proxy/network/../users", "/proxy/network/x?y=1", "/proxy/network/x#y", "proxy/network/x"
    ])
    func refusesPath(_ path: String) async throws {
        let transport = try transport()
        await #expect(throws: UniFiError.pathRefused) { try await transport.send("GET", path) }
        #expect(http.requests.isEmpty)
    }

    @Test func sendsTheKeyAsAHeaderOverHTTPS() async throws {
        let transport = try transport("gw.example:8443", key: "secret")
        _ = try await transport.send("GET", "/proxy/network/integration/v1/sites", query: ["limit": "5"])
        let request = try #require(http.requests.first)
        #expect(request.url?.absoluteString == "https://gw.example:8443/proxy/network/integration/v1/sites?limit=5")
        #expect(request.httpMethod == "GET")
        #expect(request.httpBody == nil)
        #expect(request.value(forHTTPHeaderField: "X-API-KEY") == "secret")
    }

    @Test(arguments: [
        (401, UniFiError.refused),
        (403, .refused),
        (429, .rateLimited(retryAfter: 5)),
        (500, .badStatus(500)),
        (302, .badStatus(302))
    ])
    func statuses(status: Int, error: UniFiError) async throws {
        http.setAnswer { _ in .success(HTTPResponse(status: status, retryAfter: 5)) }
        let transport = try transport()
        await #expect(throws: error) { try await transport.send("GET", "/proxy/network/x") }
    }

    @Test func gatewayAddresses() {
        #expect(GatewayAddress(" https://192.0.2.1/ ")?.text == "192.0.2.1")
        #expect(GatewayAddress("unifi.local:443")?.port == 443)
        for bad in ["", "http://x", "user@host", "host/path", "a:b", "a:0", "a:1:2", "ho st"] {
            #expect(GatewayAddress(bad) == nil, "\(bad)")
        }
    }

    @Test("Only the exact approved certificate is accepted")
    func pinning() {
        let own = CertificateGuard.fingerprint(Data("one".utf8))
        let other = CertificateGuard.fingerprint(Data("two".utf8))
        #expect(own.count == 64)
        #expect(CertificateGuard.refusal(presented: own, approved: own) == nil)
        #expect(CertificateGuard.refusal(presented: other, approved: own) == .certificateChanged(other))
        #expect(CertificateGuard.refusal(presented: own, approved: nil) == .certificateUnapproved(own))
        #expect(CertificateGuard.refusal(presented: own, approved: "") == .certificateChanged(own))
    }

    @Test("Lists longer than one page are read to the end")
    func pages() async throws {
        http.setAnswer { [http] _ in
            let page = http.requests.count
            let rows = (0..<(page == 1 ? 200 : 30))
                .map { "{\"macAddress\": \"02:00:00:0\(page):00:\(String($0 + 256, radix: 16).suffix(2))\"}" }
            return .success(HTTPResponse(status: 200, body: Data("{\"totalCount\": 230, \"data\": [\(rows.joined(separator: ","))]}".utf8)))
        }
        let site = try #require(try UniFiDecoder.sites(Data(#"{"data": [{"id": "s"}]}"#.utf8)).first)
        let clients = try await UniFiClient(transport: transport()).clients(site)
        #expect(clients.rows.count == 230)
        #expect(clients.isComplete)
        #expect(http.requests.map { $0.url?.query } == ["limit=200&offset=0", "limit=200&offset=200"])
    }

    @Test("Echo requests are valid, and only our own reply counts")
    func icmpPackets() {
        let packet = ICMPPinger.echoRequest(token: 0xABCD)
        #expect(ICMPPinger.checksum(packet) == 0)
        let reply = [0] + packet.dropFirst()
        let ipHeader = [0x45] + [UInt8](repeating: 0, count: 19)
        #expect(ICMPPinger.isReply(reply, token: 0xABCD))
        #expect(ICMPPinger.isReply(ipHeader + reply, token: 0xABCD))
        #expect(!ICMPPinger.isReply(reply, token: 0xABCE))
        #expect(!ICMPPinger.isReply(packet, token: 0xABCD))
        #expect(!ICMPPinger.isReply([], token: 1))
        #expect(!ICMPPinger.isReply([0x4F, 0], token: 1))
    }

    @Test("Files are written only in the chosen folder, and an unreadable one is moved aside")
    func folderStore() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("net-monitor-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = FolderStore(folder: folder)
        #expect(try files.read("a.json") == nil)
        try files.write(Data("1".utf8), to: "a.json")
        #expect(try files.read("a.json") == Data("1".utf8))
        try files.setAside("a.json")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["a.json.unreadable"])
    }
}

@Suite("Privacy of the public repository (D15)")
struct PrivacyTests {
    /// Every text file that could be committed, with its name.
    private static func files() throws -> [(name: String, text: String)] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let skipped: Set<String> = [".git", ".build", "build", "NewBuild", ".claude", ".swiftpm", "DerivedData", "CLAUDE.md"]
        let types: Set<String> = ["json", "swift", "py", "md", "yml", "plist", "entitlements", "resolved", "pbxproj"]
        let items = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        var files: [(name: String, text: String)] = []
        while let url = items?.nextObject() as? URL {
            if skipped.contains(url.lastPathComponent) {
                items?.skipDescendants()
            } else if types.contains(url.pathExtension) {
                try files.append((url.lastPathComponent, String(contentsOf: url, encoding: .utf8)))
            }
        }
        return files
    }

    @Test("Every MAC address starts 02:00:00")
    func macs() throws {
        let files = try Self.files()
        #expect(files.count > 20)
        for file in files {
            for match in file.text.matches(of: /\b[0-9A-Fa-f]{2}(?:[:\-][0-9A-Fa-f]{2}){5}\b/) {
                #expect(match.output.replacing("-", with: ":").hasPrefix("02:00:00"), "\(file.name): \(match.output)")
            }
        }
    }

    @Test("Every IP address is from a documentation range, or this Mac's own")
    func addresses() throws {
        let allowed = ["192.0.2.", "198.51.100.", "203.0.113.", "0.0.0.0", "127.0.0.1"]
        for file in try Self.files() {
            for match in file.text.matches(of: /\b\d{1,3}(?:\.\d{1,3}){3}\b/) {
                #expect(allowed.contains(where: match.output.hasPrefix), "\(file.name): \(match.output)")
            }
        }
    }
}
