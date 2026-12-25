import Darwin
import Foundation

/// Pings with macOS's unprivileged ICMP datagram socket (D7). Each socket is connected to its device:
/// the App Sandbox lets a connected socket receive its replies, and refuses an unconnected one.
public final class ICMPPinger: Pinger {
    private let queue = DispatchQueue(label: "com.jsglazer.netmonitor.ping")

    public init() {}

    public func ping(_ addresses: [String], timeout: Double) async -> [String: Double] {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: Self.pingAll(Array(Set(addresses)), timeout: timeout)) }
        }
    }

    private struct Probe {
        var address: String
        var socket: Int32
        var sent: UInt64
    }

    private static func pingAll(_ addresses: [String], timeout: Double) -> [String: Double] {
        let token = UInt16.random(in: 0 ... .max)
        var waiting = addresses.compactMap { address in
            send(to: address, token: token).map { Probe(address: address, socket: $0.socket, sent: $0.sent) }
        }
        defer { waiting.forEach { close($0.socket) } }
        var replies: [String: Double] = [:]
        let deadline = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + UInt64(max(0, timeout) * 1e9)
        while !waiting.isEmpty {
            let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            guard now < deadline else { break }
            var descriptors = waiting.map { pollfd(fd: $0.socket, events: Int16(POLLIN), revents: 0) }
            let ready = poll(&descriptors, nfds_t(descriptors.count), Int32((deadline - now) / 1_000_000) + 1)
            if ready < 0, errno != EINTR { break }
            guard ready > 0 else { continue }
            let received = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            var remaining: [Probe] = []
            for (probe, descriptor) in zip(waiting, descriptors) {
                guard descriptor.revents != 0 else {
                    remaining.append(probe)
                    continue
                }
                switch read(probe.socket, token: token) {
                case .reply:
                    replies[probe.address] = Double(received - probe.sent) / 1e9
                    close(probe.socket)
                case .other: remaining.append(probe)
                case .failed: close(probe.socket)
                }
            }
            waiting = remaining
        }
        return replies
    }

    private static func send(to address: String, token: UInt16) -> (socket: Int32, sent: UInt64)? {
        var target = sockaddr_in()
        target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        target.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, address, &target.sin_addr) == 1 else { return nil }
        let descriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        guard descriptor >= 0 else { return nil }
        let connected = withUnsafePointer(to: &target) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        let packet = echoRequest(token: token)
        let sent = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        guard connected == 0, fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0,
              Darwin.send(descriptor, packet, packet.count, 0) == packet.count else {
            close(descriptor)
            return nil
        }
        return (descriptor, sent)
    }

    private enum Reading { case reply, other, failed }

    private static func read(_ descriptor: Int32, token: UInt16) -> Reading {
        var buffer = [UInt8](repeating: 0, count: 512)
        let count = recv(descriptor, &buffer, buffer.count, 0)
        guard count > 0 else { return errno == EAGAIN || errno == EINTR ? .other : .failed }
        return isReply(Array(buffer.prefix(count)), token: token) ? .reply : .other
    }

    /// An ICMP echo request carrying `token` as its identifier and sequence number.
    static func echoRequest(token: UInt16) -> [UInt8] {
        let high = UInt8(token >> 8), low = UInt8(token & 0xFF)
        var packet: [UInt8] = [8, 0, 0, 0, high, low, high, low] + [UInt8](repeating: 0x6E, count: 8)
        let sum = checksum(packet)
        packet[2] = UInt8(sum >> 8)
        packet[3] = UInt8(sum & 0xFF)
        return packet
    }

    /// True for the echo reply to our request. macOS may include the IP header.
    static func isReply(_ bytes: [UInt8], token: UInt16) -> Bool {
        guard let first = bytes.first else { return false }
        let start = first >> 4 == 4 ? Int(first & 0x0F) * 4 : 0
        guard bytes.count >= start + 8, bytes[start] == 0 else { return false }
        let high = UInt8(token >> 8), low = UInt8(token & 0xFF)
        return Array(bytes[(start + 4)..<(start + 8)]) == [high, low, high, low]
    }

    static func checksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        for index in stride(from: 0, to: bytes.count, by: 2) {
            sum += UInt32(bytes[index]) << 8 + (index + 1 < bytes.count ? UInt32(bytes[index + 1]) : 0)
        }
        while sum >> 16 != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
        return ~UInt16(sum)
    }
}
