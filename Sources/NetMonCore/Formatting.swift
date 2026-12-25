import Foundation

/// Plain text for values, the same in every locale so columns line up in a monospaced font.
public enum Format {
    /// `2d 04:12:09` or `04:12:09`.
    public static func duration(_ seconds: Double) -> String {
        let total = Int(max(0, min(seconds, 1e10)))
        let clock = [total / 3600 % 24, total / 60 % 60, total % 60].map(twoDigits).joined(separator: ":")
        return total >= 86400 ? "\(total / 86400)d \(clock)" : clock
    }

    /// `12 s ago`, `5 min ago`, `3 h ago`, `9 d ago`.
    public static func age(_ seconds: Double) -> String {
        let total = Int(max(0, min(seconds, 1e10)))
        switch total {
        case ..<60: return "\(total) s ago"
        case ..<3600: return "\(total / 60) min ago"
        case ..<86400: return "\(total / 3600) h ago"
        default: return "\(total / 86400) d ago"
        }
    }

    /// Bits per second, as UniFi and speed tests show them.
    public static func rate(_ bytesPerSecond: Double) -> String {
        let bits = max(0, bytesPerSecond) * 8
        for (limit, unit) in [(1e9, "Gbps"), (1e6, "Mbps"), (1e3, "kbps")] where bits >= limit {
            let value = bits / limit
            return (value < 10 ? oneDecimal(value) : String(Int(value.rounded()))) + " " + unit
        }
        return "\(Int(bits.rounded())) bps"
    }

    /// `87M`, for the small labels on the map.
    public static func compactRate(_ bytesPerSecond: Double) -> String {
        rate(bytesPerSecond).replacingOccurrences(of: "bps", with: "").replacingOccurrences(of: " ", with: "")
    }

    public static func milliseconds(_ seconds: Double) -> String { oneDecimal(max(0, seconds) * 1000) + " ms" }

    private static func twoDigits(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }

    private static func oneDecimal(_ value: Double) -> String {
        let tenths = Int((value * 10).rounded())
        return "\(tenths / 10).\(tenths % 10)"
    }
}
