import Foundation
import NetMonCore

/// The read-only questions the app asks a UniFi gateway.
public struct UniFiClient: Sendable {
    static let pageSize = 200
    static let mostPages = 25

    private let transport: UniFiTransport

    public init(transport: UniFiTransport) { self.transport = transport }

    public func site() async throws(UniFiError) -> OfficialSite {
        let data = try await transport.send("GET", "/proxy/network/integration/v1/sites")
        guard let sites = try? UniFiDecoder.sites(data), let site = sites.first(where: { $0.internalReference == "default" }) ?? sites.first
        else { throw .unreadable }
        return site
    }

    public func devices(_ site: OfficialSite) async throws(UniFiError) -> RowSet<OfficialDeviceRow> {
        try await pages("/proxy/network/integration/v1/sites/\(site.id)/devices", UniFiDecoder.officialDevices)
    }

    public func clients(_ site: OfficialSite) async throws(UniFiError) -> RowSet<OfficialClientRow> {
        try await pages("/proxy/network/integration/v1/sites/\(site.id)/clients", UniFiDecoder.officialClients)
    }

    public func legacyDevices(_ site: OfficialSite) async throws(UniFiError) -> RowSet<LegacyDeviceRow> {
        try await legacy(site, "stat/device", UniFiDecoder.legacyDevices)
    }

    public func legacyClients(_ site: OfficialSite) async throws(UniFiError) -> RowSet<LegacyClientRow> {
        try await legacy(site, "stat/sta", UniFiDecoder.legacyClients)
    }

    public func rememberedClients(_ site: OfficialSite) async throws(UniFiError) -> RowSet<RememberedClientRow> {
        try await legacy(site, "rest/user", UniFiDecoder.rememberedClients)
    }

    private func legacy<Row>(
        _ site: OfficialSite,
        _ path: String,
        _ decode: (Data) throws -> RowSet<Row>
    ) async throws(UniFiError) -> RowSet<Row> {
        let data = try await transport.send("GET", "/proxy/network/api/s/\(site.internalReference ?? "default")/\(path)")
        do { return try decode(data) } catch { throw .unreadable }
    }

    /// The official API returns at most 200 rows at a time.
    private func pages<Row>(_ path: String, _ decode: (Data) throws -> RowSet<Row>) async throws(UniFiError) -> RowSet<Row> {
        var all = RowSet<Row>(rows: [])
        for _ in 0..<Self.mostPages {
            let offset = all.rows.count + all.skipped
            let data = try await transport.send("GET", path, query: ["limit": "\(Self.pageSize)", "offset": "\(offset)"])
            let page: RowSet<Row>
            do { page = try decode(data) } catch { throw .unreadable }
            all.rows += page.rows
            all.skipped += page.skipped
            all.totalCount = page.totalCount
            let received = page.rows.count + page.skipped
            if received == 0 || all.rows.count + all.skipped >= (page.totalCount ?? 0) { break }
        }
        return all
    }
}
