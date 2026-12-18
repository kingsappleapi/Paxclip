import Darwin
import Foundation

public enum FileTransferLocalNetworkError: Error, LocalizedError, Sendable, Equatable {
    case emptyHost
    case dnsLookupFailed(String)
    case nonLocalAddress(String)

    public var errorDescription: String? {
        switch self {
        case .emptyHost:
            return "Enter a local-network address."
        case .dnsLookupFailed(let host):
            return "Could not resolve host \"\(host)\" on the local network."
        case .nonLocalAddress(let host):
            return "Connections to \"\(host)\" are blocked because Paxclip only allows local-network addresses."
        }
    }
}

/// Enforces ADR 0008's `Local Network` address boundary across all LAN file-transfer paths:
/// Loopback (`127.0.0.0/8`, `::1`), Link-Local (`169.254.0.0/16`, `fe80::/10`),
/// RFC 1918 (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`), IPv6 ULA (`fc00::/7`),
/// and RFC 6598 (`100.64.0.0/10`), unwrapping IPv4-mapped IPv6 (`::ffff:a.b.c.d`).
public enum FileTransferLocalNetworkPolicy: Sendable {
    public struct ResolvedAddress: Sendable, Equatable {
        public let numericIP: String
        public let isIPv6: Bool

        public init(numericIP: String, isIPv6: Bool) {
            self.numericIP = numericIP
            self.isIPv6 = isIPv6
        }
    }

    public static func normalizeHost(_ raw: String) -> String {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if host.hasPrefix("["), host.hasSuffix("]"), host.count >= 2 {
            host = String(host.dropFirst().dropLast())
        }
        if let zoneIndex = host.firstIndex(of: "%") {
            host = String(host[..<zoneIndex])
        }
        if host.hasSuffix(".") && host.count > 1 {
            host.removeLast()
        }
        return host
    }

    public static func isAllowedIPv4Bytes(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) -> Bool {
        _ = (b2, b3)
        if b0 == 127 { return true }                       // Loopback 127.0.0.0/8
        if b0 == 169 && b1 == 254 { return true }          // Link-Local 169.254.0.0/16
        if b0 == 10 { return true }                        // RFC 1918 10.0.0.0/8
        if b0 == 172 && (16...31).contains(b1) { return true } // RFC 1918 172.16.0.0/12
        if b0 == 192 && b1 == 168 { return true }          // RFC 1918 192.168.0.0/16
        if b0 == 100 && (64...127).contains(b1) { return true } // CGNAT / Tailscale 100.64.0.0/10
        return false
    }

    public static func isAllowedIPv4(_ addr: in_addr) -> Bool {
        let hostOrder = UInt32(bigEndian: addr.s_addr)
        let b0 = UInt8((hostOrder >> 24) & 0xff)
        let b1 = UInt8((hostOrder >> 16) & 0xff)
        let b2 = UInt8((hostOrder >> 8) & 0xff)
        let b3 = UInt8(hostOrder & 0xff)
        return isAllowedIPv4Bytes(b0, b1, b2, b3)
    }

    public static func isAllowedIPv6(_ addr: in6_addr) -> Bool {
        let bytes = withUnsafeBytes(of: addr) { Array($0) }
        guard bytes.count == 16 else { return false }
        // Unwrap IPv4-mapped IPv6 (::ffff:a.b.c.d).
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xff && bytes[11] == 0xff {
            return isAllowedIPv4Bytes(bytes[12], bytes[13], bytes[14], bytes[15])
        }
        // Loopback ::1
        if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 {
            return true
        }
        // Link-local fe80::/10
        if bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80 {
            return true
        }
        // Unique Local Address fc00::/7
        if (bytes[0] & 0xfe) == 0xfc {
            return true
        }
        return false
    }

    public static func tryParseLiteralIP(_ raw: String) -> (numericIP: String, isIPv6: Bool, allowed: Bool)? {
        let host = normalizeHost(raw)
        guard !host.isEmpty else { return nil }

        var v4 = in_addr()
        if inet_pton(AF_INET, host, &v4) == 1 {
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            let formatted = inet_ntop(AF_INET, &v4, &buf, socklen_t(buf.count)).map { String(cString: $0) } ?? host
            return (formatted, false, isAllowedIPv4(v4))
        }

        var v6 = in6_addr()
        if inet_pton(AF_INET6, host, &v6) == 1 {
            var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            let formatted = inet_ntop(AF_INET6, &v6, &buf, socklen_t(buf.count)).map { String(cString: $0) } ?? host
            return (formatted, true, isAllowedIPv6(v6))
        }

        return nil
    }

    public static func isAllowedLiteral(_ raw: String) -> Bool {
        tryParseLiteralIP(raw)?.allowed == true
    }

    public static func isAllowedNonLoopbackIPv4(_ raw: String) -> Bool {
        guard let parsed = tryParseLiteralIP(raw), !parsed.isIPv6, parsed.allowed else { return false }
        var v4 = in_addr()
        guard inet_pton(AF_INET, parsed.numericIP, &v4) == 1 else { return false }
        let b0 = UInt8((UInt32(bigEndian: v4.s_addr) >> 24) & 0xff)
        return b0 != 127
    }

    public static func resolveLocalHost(
        _ rawHost: String,
        port: UInt16,
        resolver: ((String, UInt16) throws -> [String])? = nil
    ) throws -> ResolvedAddress {
        let host = normalizeHost(rawHost)
        guard !host.isEmpty else { throw FileTransferLocalNetworkError.emptyHost }

        if let literal = tryParseLiteralIP(host) {
            guard literal.allowed else {
                throw FileTransferLocalNetworkError.nonLocalAddress(rawHost)
            }
            return ResolvedAddress(numericIP: literal.numericIP, isIPv6: literal.isIPv6)
        }

        let candidates: [String]
        if let resolver {
            candidates = try resolver(host, port)
        } else {
            candidates = try systemLookup(host: host, port: port)
        }
        guard !candidates.isEmpty else {
            throw FileTransferLocalNetworkError.dnsLookupFailed(rawHost)
        }

        var firstAllowed: ResolvedAddress?
        for candidate in candidates {
            guard let parsed = tryParseLiteralIP(candidate), parsed.allowed else {
                throw FileTransferLocalNetworkError.nonLocalAddress(rawHost)
            }
            if firstAllowed == nil {
                firstAllowed = ResolvedAddress(numericIP: parsed.numericIP, isIPv6: parsed.isIPv6)
            }
        }
        guard let selected = firstAllowed else {
            throw FileTransferLocalNetworkError.dnsLookupFailed(rawHost)
        }
        return selected
    }

    private static func systemLookup(host: String, port: UInt16) throws -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &result)
        guard status == 0, let head = result else {
            throw FileTransferLocalNetworkError.dnsLookupFailed(host)
        }
        defer { freeaddrinfo(head) }

        var ips: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = head
        while let current = cursor {
            if let sa = current.pointee.ai_addr {
                switch Int32(sa.pointee.sa_family) {
                case AF_INET:
                    let addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                    var mutableAddr = addr
                    var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    if let cstr = inet_ntop(AF_INET, &mutableAddr, &buf, socklen_t(buf.count)) {
                        ips.append(String(cString: cstr))
                    }
                case AF_INET6:
                    let addr = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                    var mutableAddr = addr
                    var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                    if let cstr = inet_ntop(AF_INET6, &mutableAddr, &buf, socklen_t(buf.count)) {
                        ips.append(String(cString: cstr))
                    }
                default:
                    break
                }
            }
            cursor = current.pointee.ai_next
        }
        return ips
    }
}
