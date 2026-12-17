using System;
using System.Net;
using System.Net.Sockets;

namespace Clipman
{
    /// <summary>
    /// Enforces the Local Network boundary (loopback, link-local, RFC 1918,
    /// IPv6 ULA, and 100.64.0.0/10 private tunnels) for all peer connections.
    /// </summary>
    internal static class LocalNetworkPolicy
    {
        public static bool IsAllowedAddress(IPAddress address)
        {
            if (address == null) return false;
            if (address.Equals(IPAddress.Any) ||
                address.Equals(IPAddress.IPv6Any) ||
                address.Equals(IPAddress.None) ||
                address.Equals(IPAddress.Broadcast))
            {
                return false;
            }

            if (address.AddressFamily == AddressFamily.InterNetworkV6)
            {
                var bytes = address.GetAddressBytes();
                if (bytes.Length != 16) return false;
                if (IsIPv4MappedIPv6(bytes))
                {
                    var mapped = new IPAddress(new[] { bytes[12], bytes[13], bytes[14], bytes[15] });
                    return IsAllowedAddress(mapped);
                }

                if (IPAddress.IsLoopback(address)) return true;
                // Link-local fe80::/10
                if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80) return true;
                // Unique local addresses fc00::/7
                if ((bytes[0] & 0xfe) == 0xfc) return true;
                return false;
            }

            if (address.AddressFamily == AddressFamily.InterNetwork)
            {
                var bytes = address.GetAddressBytes();
                if (bytes.Length != 4) return false;
                // Loopback 127.0.0.0/8
                if (bytes[0] == 127) return true;
                // RFC 1918 10.0.0.0/8
                if (bytes[0] == 10) return true;
                // RFC 1918 172.16.0.0/12
                if (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) return true;
                // RFC 1918 192.168.0.0/16
                if (bytes[0] == 192 && bytes[1] == 168) return true;
                // Link-local 169.254.0.0/16
                if (bytes[0] == 169 && bytes[1] == 254) return true;
                // Private tunnel / CGNAT 100.64.0.0/10
                if (bytes[0] == 100 && (bytes[1] & 0xc0) == 64) return true;
                return false;
            }

            return false;
        }

        public static bool TryParseAllowedAddress(string addressText, out IPAddress address)
        {
            address = null;
            var normalized = StripBrackets(addressText);
            if (string.IsNullOrEmpty(normalized)) return false;
            IPAddress parsed;
            if (!IPAddress.TryParse(normalized, out parsed)) return false;
            if (!IsAllowedAddress(parsed)) return false;
            address = parsed;
            return true;
        }

        public static bool TryResolveAllowedHost(string hostOrAddress, out IPAddress resolved, out string error,
            Func<string, IPAddress[]> resolver = null)
        {
            resolved = null;
            error = string.Empty;
            var normalized = StripBrackets(hostOrAddress);
            if (string.IsNullOrEmpty(normalized) ||
                normalized.IndexOf("://", StringComparison.Ordinal) >= 0 ||
                normalized.IndexOf('/') >= 0 ||
                normalized.IndexOf('\\') >= 0 ||
                normalized.IndexOf('?') >= 0 ||
                normalized.IndexOf('#') >= 0 ||
                HasWhitespace(normalized))
            {
                error = Localization.T("Enter a local IP address or local network host name without a scheme or path.");
                return false;
            }

            IPAddress literal;
            if (IPAddress.TryParse(normalized, out literal))
            {
                if (!IsAllowedAddress(literal))
                {
                    error = Localization.T("Only local or private network addresses are allowed.");
                    return false;
                }
                resolved = literal;
                return true;
            }

            if (normalized.IndexOf(':') >= 0)
            {
                error = Localization.T("Enter the host name or IP address separately from the port number.");
                return false;
            }

            IPAddress[] addresses;
            try
            {
                var resolve = resolver ?? Dns.GetHostAddresses;
                addresses = resolve(normalized);
            }
            catch (Exception ex)
            {
                error = Localization.T("Could not resolve that local network host name: ") + ex.Message;
                return false;
            }

            if (addresses == null || addresses.Length == 0)
            {
                error = Localization.T("Could not resolve that local network host name.");
                return false;
            }

            IPAddress preferred = null;
            for (var index = 0; index < addresses.Length; index++)
            {
                var candidate = addresses[index];
                if (!IsAllowedAddress(candidate))
                {
                    error = Localization.T("Only local or private network addresses are allowed.");
                    return false;
                }
                if (preferred == null ||
                    (preferred.AddressFamily != AddressFamily.InterNetwork &&
                     candidate.AddressFamily == AddressFamily.InterNetwork))
                {
                    preferred = candidate;
                }
            }

            if (preferred == null)
            {
                error = Localization.T("Only local or private network addresses are allowed.");
                return false;
            }

            resolved = preferred;
            return true;
        }

        public static IPAddress ResolveAllowedHost(string hostOrAddress, Func<string, IPAddress[]> resolver = null)
        {
            IPAddress resolved;
            string error;
            if (!TryResolveAllowedHost(hostOrAddress, out resolved, out error, resolver))
            {
                throw new InvalidOperationException(error);
            }
            return resolved;
        }

        private static bool IsIPv4MappedIPv6(byte[] bytes)
        {
            for (var index = 0; index < 10; index++)
            {
                if (bytes[index] != 0) return false;
            }
            return bytes[10] == 0xff && bytes[11] == 0xff;
        }

        private static string StripBrackets(string value)
        {
            if (string.IsNullOrWhiteSpace(value)) return string.Empty;
            var trimmed = value.Trim();
            if (trimmed.StartsWith("[", StringComparison.Ordinal) &&
                trimmed.EndsWith("]", StringComparison.Ordinal) &&
                trimmed.Length >= 2)
            {
                return trimmed.Substring(1, trimmed.Length - 2).Trim();
            }
            return trimmed;
        }

        private static bool HasWhitespace(string value)
        {
            for (var index = 0; index < value.Length; index++)
            {
                if (char.IsWhiteSpace(value[index])) return true;
            }
            return false;
        }
    }
}
