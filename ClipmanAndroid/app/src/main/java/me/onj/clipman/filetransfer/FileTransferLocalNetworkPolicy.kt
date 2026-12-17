package me.onj.clipman.filetransfer

import me.onj.clipman.Localization

import java.net.InetAddress

/**
 * Enforces the Local Network boundary defined in ADR-0008.
 *
 * Allowed ranges: Loopback (`127.0.0.0/8`, `::1`), Link-Local (`169.254.0.0/16`, `fe80::/10`),
 * RFC 1918 private (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`), IPv6 ULA (`fc00::/7`),
 * and private tunnel CGNAT (`100.64.0.0/10`). IPv4-mapped IPv6 (`::ffff:0:0/96`) is unwrapped to
 * IPv4 before checking.
 */
object FileTransferLocalNetworkPolicy {
    fun isAllowedAddress(address: InetAddress?): Boolean {
        if (address == null) return false
        val raw = unwrapMappedIpv4(address.address)
        return when (raw.size) {
            4 -> isAllowedIpv4(raw)
            16 -> isAllowedIpv6(raw)
            else -> false
        }
    }

    fun isAllowedLiteral(host: String?): Boolean {
        val literal = tryParseLiteralAddress(host) ?: return false
        return isAllowedAddress(literal)
    }

    fun tryParseLiteralAddress(host: String?): InetAddress? {
        if (host.isNullOrBlank()) return null
        var candidate = host.trim()
        if (candidate.startsWith('[') && candidate.endsWith(']') && candidate.length >= 2) {
            candidate = candidate.substring(1, candidate.length - 1).trim()
        }
        val zoneIdx = candidate.indexOf('%')
        if (zoneIdx >= 0) {
            candidate = candidate.substring(0, zoneIdx)
        }
        if (candidate.isEmpty()) return null

        val ipv4 = parseIpv4Bytes(candidate)
        if (ipv4 != null) {
            return runCatching { InetAddress.getByAddress(ipv4) }.getOrNull()
        }

        // Only pass syntactic IPv6 literals (containing ':') to getByName so it never triggers DNS.
        if (!candidate.contains(':')) return null
        return runCatching { InetAddress.getByName(candidate) }.getOrNull()
    }

    fun resolveAllowedAddress(host: String?): InetAddress {
        if (host.isNullOrBlank()) {
            throw IllegalArgumentException(Localization.t("Only local network addresses are allowed."))
        }
        var clean = host.trim()
        if (clean.startsWith('[') && clean.endsWith(']') && clean.length >= 2) {
            clean = clean.substring(1, clean.length - 1).trim()
        }
        if (clean.isEmpty()) {
            throw IllegalArgumentException(Localization.t("Only local network addresses are allowed."))
        }

        val literal = tryParseLiteralAddress(clean)
        if (literal != null) {
            if (!isAllowedAddress(literal)) {
                throw IllegalArgumentException(
                    Localization.format("Address {0} is outside the local network and is not allowed.", host.trim())
                )
            }
            return literal
        }

        val resolved = try {
            InetAddress.getAllByName(clean)
        } catch (ex: Exception) {
            throw IllegalArgumentException(
                Localization.format("Host {0} could not be resolved on the local network.", clean),
                ex
            )
        }
        if (resolved.isEmpty() || resolved.any { !isAllowedAddress(it) }) {
            throw IllegalArgumentException(
                Localization.format("Host {0} resolves outside the local network and is not allowed.", clean)
            )
        }
        return resolved[0]
    }

    private fun unwrapMappedIpv4(bytes: ByteArray): ByteArray {
        if (bytes.size != 16) return bytes
        for (i in 0 until 10) {
            if (bytes[i] != 0.toByte()) return bytes
        }
        if (bytes[10] != 0xFF.toByte() || bytes[11] != 0xFF.toByte()) return bytes
        return bytes.copyOfRange(12, 16)
    }

    private fun isAllowedIpv4(b: ByteArray): Boolean {
        val b0 = b[0].toInt() and 0xFF
        val b1 = b[1].toInt() and 0xFF
        // Unspecified (0.0.0.0/8), broadcast (255.255.255.255), and multicast (224.0.0.0/4)
        if (b0 == 0 || b0 >= 224) return false
        // Loopback 127.0.0.0/8
        if (b0 == 127) return true
        // Link-local 169.254.0.0/16
        if (b0 == 169 && b1 == 254) return true
        // RFC 1918: 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16
        if (b0 == 10) return true
        if (b0 == 172 && b1 in 16..31) return true
        if (b0 == 192 && b1 == 168) return true
        // Private tunnel / CGNAT: 100.64.0.0/10
        if (b0 == 100 && (b1 and 0xC0) == 64) return true
        return false
    }

    private fun isAllowedIpv6(b: ByteArray): Boolean {
        val b0 = b[0].toInt() and 0xFF
        val b1 = b[1].toInt() and 0xFF
        // Unspecified ::
        var allZero = true
        for (byte in b) {
            if (byte != 0.toByte()) {
                allZero = false
                break
            }
        }
        if (allZero) return false
        // Multicast ff00::/8
        if (b0 == 0xFF) return false
        // Loopback ::1
        var prefixZero = true
        for (i in 0 until 15) {
            if (b[i] != 0.toByte()) {
                prefixZero = false
                break
            }
        }
        if (prefixZero && b[15] == 1.toByte()) return true
        // Link-local fe80::/10
        if (b0 == 0xFE && (b1 and 0xC0) == 0x80) return true
        // Unique local fc00::/7
        if ((b0 and 0xFE) == 0xFC) return true
        return false
    }

    private fun parseIpv4Bytes(value: String): ByteArray? {
        val parts = value.split('.')
        if (parts.size != 4) return null
        val out = ByteArray(4)
        for (i in 0 until 4) {
            val part = parts[i]
            if (part.isEmpty() || part.length > 3) return null
            for (ch in part) {
                if (ch !in '0'..'9') return null
            }
            val octet = part.toIntOrNull() ?: return null
            if (octet !in 0..255) return null
            out[i] = octet.toByte()
        }
        return out
    }
}
