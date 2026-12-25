import CryptoKit
import Foundation
import NetMonCore
import Security
import Synchronization

/// The only place that creates a URLSession. Each connection must present exactly the approved
/// certificate; otherwise the TLS handshake is cancelled, so no request or key is ever sent.
public final class PinnedHTTPClient: HTTPClient {
    private let session: URLSession
    private let guardian: CertificateGuard

    /// - Parameter approvedCertificate: SHA-256 of the certificate the user approved, or nil to learn
    ///   what the gateway presents without completing a connection.
    public init(approvedCertificate: String?) {
        guardian = CertificateGuard(approved: approvedCertificate)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration, delegate: guardian, delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    public func cancelAll() { session.getAllTasks { $0.forEach { $0.cancel() } } }

    public func send(_ request: URLRequest) async throws(UniFiError) -> HTTPResponse {
        do {
            let (body, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw UniFiError.unreadable }
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
            return HTTPResponse(status: http.statusCode, body: body, retryAfter: retryAfter)
        } catch let error as UniFiError {
            throw error
        } catch {
            if let refusal = guardian.takeRefusal() { throw refusal }
            throw .unreachable(error.localizedDescription)
        }
    }
}

final class CertificateGuard: NSObject, URLSessionTaskDelegate, Sendable {
    private let approved: String?
    private let refusal = Mutex<UniFiError?>(nil)

    init(approved: String?) { self.approved = approved }

    /// What to do with a certificate: nil accepts it, and only an exact match with the approved
    /// fingerprint is accepted.
    static func refusal(presented: String, approved: String?) -> UniFiError? {
        guard let approved else { return .certificateUnapproved(presented) }
        return presented == approved ? nil : .certificateChanged(presented)
    }

    static func fingerprint(_ certificate: Data) -> String {
        SHA256.hash(data: certificate).map { byte in
            let hex = String(byte, radix: 16)
            return hex.count == 1 ? "0" + hex : hex
        }.joined()
    }

    func takeRefusal() -> UniFiError? {
        refusal.withLock { value in
            defer { value = nil }
            return value
        }
    }

    func urlSession(
        _: URLSession,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
        else { return (.cancelAuthenticationChallenge, nil) }
        let presented = Self.fingerprint(SecCertificateCopyData(leaf) as Data)
        if let refused = Self.refusal(presented: presented, approved: approved) {
            refusal.withLock { $0 = refused }
            return (.cancelAuthenticationChallenge, nil)
        }
        return (.useCredential, URLCredential(trust: trust))
    }

    /// A redirect could carry the key to another host, so none is followed.
    func urlSession(
        _: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest
    ) async -> URLRequest? { nil }
}
