import Foundation
@testable import NetMonServices
import Network
import Security
import Synchronization
import Testing

/// The real client against a real HTTPS server on this Mac, with a certificate made for the test.
@Suite("Certificate check over TLS", .timeLimit(.minutes(1)))
struct PinningTests {
    private func send(to server: TestServer, approved: String?, path: String = "/proxy/network/x") async throws -> Data {
        let gateway = try #require(GatewayAddress("localhost:\(server.port)"))
        let http = PinnedHTTPClient(approvedCertificate: approved)
        return try await UniFiTransport(gateway: gateway, apiKey: "secret", http: http).send("GET", path)
    }

    @Test("Without the approved certificate nothing is sent; with it the request goes through")
    func pinning() async throws {
        let server = try await TestServer()
        defer { server.stop() }
        let own = server.fingerprint
        await #expect(throws: UniFiError.certificateUnapproved(own)) { try await send(to: server, approved: nil) }
        let other = String(repeating: "0", count: 64)
        await #expect(throws: UniFiError.certificateChanged(own)) { try await send(to: server, approved: other) }
        #expect(server.requests.isEmpty)

        #expect(try await send(to: server, approved: own) == Data("ok".utf8))
        #expect(server.requests.count == 1)
        #expect(server.requests.first?.lowercased().contains("x-api-key: secret") == true)
    }

    @Test("A redirect is not followed")
    func redirect() async throws {
        let server = try await TestServer()
        defer { server.stop() }
        await #expect(throws: UniFiError.badStatus(302)) {
            try await send(to: server, approved: server.fingerprint, path: "/proxy/network/redirect")
        }
        #expect(server.requests.count == 1)
    }
}

/// Answers every request with "ok", or with a redirect to itself. It keeps what it was sent.
private final class TestServer: Sendable {
    private final class Log: Sendable {
        let requests = Mutex<[String]>([])
    }

    let port: UInt16
    let fingerprint: String
    private let listener: NWListener
    private let log = Log()

    var requests: [String] { log.requests.withLock { $0 } }

    init() async throws {
        let (identity, certificate) = try Self.makeIdentity()
        fingerprint = CertificateGuard.fingerprint(certificate)
        let tls = NWProtocolTLS.Options()
        try sec_protocol_options_set_local_identity(tls.securityProtocolOptions, #require(sec_identity_create(identity)))
        let parameters = NWParameters(tls: tls)
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [log] in Self.answer($0, log) }
        let (states, state) = AsyncStream.makeStream(of: Bool.self)
        listener.stateUpdateHandler = { new in
            switch new {
            case .ready: state.yield(true)
            case .failed, .cancelled: state.yield(false)
            default: break
            }
        }
        listener.start(queue: .global())
        let isReady = await states.first { _ in true }
        try #require(isReady == true)
        port = try #require(listener.port?.rawValue)
    }

    func stop() { listener.cancel() }

    private static func answer(_ connection: NWConnection, _ log: Log) {
        connection.start(queue: .global())
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
            guard let data else { return connection.cancel() }
            let request = String(bytes: data, encoding: .utf8) ?? ""
            log.requests.withLock { $0.append(request) }
            let head = request.contains("/redirect ") ? "302 Found\r\nLocation: /proxy/network/x" : "200 OK"
            let reply = "HTTP/1.1 \(head)\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"
            connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    /// A new key and certificate each time, so none is ever in the repository. Neither touches the Keychain.
    private static func makeIdentity() throws -> (SecIdentity, Data) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("net-monitor-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try openssl(["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-subj", "/CN=localhost",
                     "-keyout", "key.pem", "-out", "cert.pem"], in: folder)
        try openssl(["pkcs12", "-export", "-inkey", "key.pem", "-in", "cert.pem", "-passout", "pass:test", "-out", "id.p12"], in: folder)
        let file = try Data(contentsOf: folder.appendingPathComponent("id.p12"))
        let options: [CFString: Any] = [kSecImportExportPassphrase: "test", kSecImportToMemoryOnly: true]
        var items: CFArray?
        try #require(SecPKCS12Import(file as CFData, options as CFDictionary, &items) == errSecSuccess)
        let item = try #require((items as? [[CFString: Any]])?.first)
        let value = try #require(item[kSecImportItemIdentity]) as CFTypeRef
        try #require(CFGetTypeID(value) == SecIdentityGetTypeID())
        let identity = unsafeDowncast(value, to: SecIdentity.self)
        var certificate: SecCertificate?
        try #require(SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess)
        return try (identity, SecCertificateCopyData(#require(certificate)) as Data)
    }

    private static func openssl(_ arguments: [String], in folder: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
    }
}
