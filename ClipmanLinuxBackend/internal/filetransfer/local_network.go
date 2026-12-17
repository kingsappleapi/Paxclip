package filetransfer

import (
	"context"
	"errors"
	"fmt"
	"net"
	"strings"
	"unicode"
)

var lookupIPAddrs = func(ctx context.Context, host string) ([]net.IPAddr, error) {
	return net.DefaultResolver.LookupIPAddr(ctx, host)
}

// IsLocalNetworkIP reports whether ip falls within the allowed Local Network boundary (ADR-0008):
// Loopback (127.0.0.0/8, ::1), Link-Local (169.254.0.0/16, fe80::/10),
// RFC 1918 (10/8, 172.16/12, 192.168/16), IPv6 ULA (fc00::/7), and private tunnels (100.64.0.0/10).
// IPv4-mapped IPv6 addresses are unwrapped to IPv4 first.
func IsLocalNetworkIP(ip net.IP) bool {
	if ip == nil {
		return false
	}
	if v4 := ip.To4(); v4 != nil {
		if v4[0] == 0 || v4[0] >= 224 {
			return false
		}
		if v4[0] == 127 {
			return true
		}
		if v4[0] == 169 && v4[1] == 254 {
			return true
		}
		if v4[0] == 10 {
			return true
		}
		if v4[0] == 172 && v4[1] >= 16 && v4[1] <= 31 {
			return true
		}
		if v4[0] == 192 && v4[1] == 168 {
			return true
		}
		if v4[0] == 100 && (v4[1]&0xC0) == 64 {
			return true
		}
		return false
	}
	v6 := ip.To16()
	if len(v6) != net.IPv6len {
		return false
	}
	if v6.IsUnspecified() || v6.IsMulticast() {
		return false
	}
	if v6.IsLoopback() {
		return true
	}
	if v6[0] == 0xFE && (v6[1]&0xC0) == 0x80 {
		return true
	}
	if (v6[0] & 0xFE) == 0xFC {
		return true
	}
	return false
}

// TryParseLiteralIP parses a literal IPv4 or IPv6 address (with optional brackets or zone)
// without performing any DNS lookup.
func TryParseLiteralIP(host string) (net.IP, bool) {
	clean := cleanHostString(host)
	if clean == "" {
		return nil, false
	}
	ip := net.ParseIP(clean)
	if ip == nil {
		return nil, false
	}
	return ip, true
}

// IsLocalNetworkAddress reports whether address is a literal IP inside the Local Network boundary.
func IsLocalNetworkAddress(address string) bool {
	ip, ok := TryParseLiteralIP(address)
	return ok && IsLocalNetworkIP(ip)
}

// ResolveLocalNetworkHost validates a literal IP or resolves a hostname via DNS, requiring that
// every resolved IP falls inside the Local Network boundary to prevent DNS rebinding and public egress.
func ResolveLocalNetworkHost(ctx context.Context, host string) (net.IP, error) {
	trimmed := strings.TrimSpace(host)
	if trimmed == "" {
		return nil, errors.New("Only local network addresses are allowed.")
	}
	if strings.Contains(trimmed, "://") ||
		strings.ContainsAny(trimmed, "/\\?#") ||
		strings.IndexFunc(trimmed, unicode.IsSpace) >= 0 {
		return nil, fmt.Errorf("Address %q is not a valid local network host.", trimmed)
	}
	clean := cleanHostString(trimmed)
	if clean == "" {
		return nil, errors.New("Only local network addresses are allowed.")
	}
	if ip, ok := TryParseLiteralIP(clean); ok {
		if !IsLocalNetworkIP(ip) {
			return nil, fmt.Errorf("Address %s is outside the local network and is not allowed.", trimmed)
		}
		return ip, nil
	}
	// Reject host:port strings when not an IPv6 literal.
	if strings.Contains(clean, ":") {
		return nil, fmt.Errorf("Address %q is not a valid local network host.", trimmed)
	}
	if ctx == nil {
		ctx = context.Background()
	}
	addrs, err := lookupIPAddrs(ctx, clean)
	if err != nil || len(addrs) == 0 {
		return nil, fmt.Errorf("Host %q could not be resolved on the local network.", clean)
	}
	var chosen net.IP
	for _, entry := range addrs {
		if !IsLocalNetworkIP(entry.IP) {
			return nil, fmt.Errorf("Host %q resolves outside the local network and is not allowed.", clean)
		}
		if chosen == nil {
			chosen = entry.IP
		} else if chosen.To4() == nil && entry.IP.To4() != nil {
			chosen = entry.IP
		}
	}
	return chosen, nil
}

func cleanHostString(raw string) string {
	s := strings.TrimSpace(raw)
	if strings.HasPrefix(s, "[") && strings.HasSuffix(s, "]") && len(s) >= 2 {
		s = strings.TrimSpace(s[1 : len(s)-1])
	}
	if zone := strings.IndexByte(s, '%'); zone >= 0 {
		s = s[:zone]
	}
	return strings.TrimSpace(s)
}
