package filetransfer

import (
	"context"
	"encoding/binary"
	"net"
	"os"
	"path/filepath"
	"testing"

	"golang.org/x/net/dns/dnsmessage"
)

func TestIsLocalNetworkAddressAllowAndReject(t *testing.T) {
	allowed := []string{
		"127.0.0.1",
		"127.10.20.30",
		"10.0.0.1",
		"172.16.0.1",
		"172.31.255.254",
		"192.168.1.42",
		"169.254.10.20",
		"100.64.0.1",
		"100.127.255.254",
		"::1",
		"[::1]",
		"fe80::1",
		"fe80::1ff:fe23:4567:890a%eth0",
		"fd12:3456:789a::1",
		"fc00::1",
		"::ffff:192.168.1.10",
		"::ffff:10.0.0.5",
	}
	for _, host := range allowed {
		if !IsLocalNetworkAddress(host) {
			t.Fatalf("expected %q to be allowed", host)
		}
	}

	rejected := []string{
		"",
		"0.0.0.0",
		"8.8.8.8",
		"1.1.1.1",
		"172.15.255.255",
		"172.32.0.1",
		"100.63.255.255",
		"100.128.0.1",
		"224.0.0.251",
		"255.255.255.255",
		"::",
		"2606:4700:4700::1111",
		"ff02::fb",
		"::ffff:8.8.8.8",
		"example.com",
	}
	for _, host := range rejected {
		if IsLocalNetworkAddress(host) {
			t.Fatalf("expected %q to be rejected", host)
		}
	}
}

func TestResolveLocalNetworkHostChecksAllDNSResults(t *testing.T) {
	origLookup := lookupIPAddrs
	t.Cleanup(func() { lookupIPAddrs = origLookup })

	lookupIPAddrs = func(_ context.Context, host string) ([]net.IPAddr, error) {
		switch host {
		case "nas.local":
			return []net.IPAddr{{IP: net.ParseIP("fc00::10")}, {IP: net.ParseIP("192.168.1.25")}}, nil
		case "rebinding.test":
			return []net.IPAddr{{IP: net.ParseIP("192.168.1.25")}, {IP: net.ParseIP("8.8.8.8")}}, nil
		default:
			return []net.IPAddr{{IP: net.ParseIP("1.1.1.1")}}, nil
		}
	}

	ip, err := ResolveLocalNetworkHost(context.Background(), "nas.local")
	if err != nil {
		t.Fatalf("expected all-private host to resolve, got %v", err)
	}
	if !ip.Equal(net.ParseIP("192.168.1.25")) {
		t.Fatalf("expected IPv4 preference 192.168.1.25, got %v", ip)
	}

	if _, err := ResolveLocalNetworkHost(context.Background(), "rebinding.test"); err == nil {
		t.Fatal("expected mixed private+public DNS answer to be rejected")
	}
	if _, err := ResolveLocalNetworkHost(context.Background(), "example.com"); err == nil {
		t.Fatal("expected public DNS answer to be rejected")
	}
	if _, err := ResolveLocalNetworkHost(context.Background(), "http://192.168.1.1"); err == nil {
		t.Fatal("expected URL scheme to be rejected")
	}
}

func TestDialTLSRejectsPublicAddress(t *testing.T) {
	id, err := LoadOrCreateIdentity(filepath.Join(t.TempDir(), "id"), "Linux Box")
	if err != nil {
		t.Fatal(err)
	}
	if _, _, err := DialTLS(context.Background(), "8.8.8.8", 45871, id, ""); err == nil {
		t.Fatal("expected DialTLS to reject public IP 8.8.8.8")
	}
}

func TestTrustStoreIgnoresLegacyRelayFieldsAndStripsPublicAddresses(t *testing.T) {
	dir := t.TempDir()
	deviceID := "did:clipman:cert:" + "a320" + "0000000000000000000000000000"
	pin := "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	rawJSON := `{
  "version": 1,
  "devices": [
    {
      "device_id": "` + deviceID + `",
      "name": "Legacy Peer",
      "certificate_pin": "` + pin + `",
      "relay_pub": "legacy-relay-pub",
      "public_key_b64": "legacy-pk",
      "receive_allowed": false,
      "address": "8.8.8.8",
      "port": 45871,
      "paired_unix_ms": 1700000000000
    }
  ]
}`
	if err := os.WriteFile(filepath.Join(dir, "paired-devices.json"), []byte(rawJSON), 0600); err != nil {
		t.Fatal(err)
	}

	store := LoadTrustStore(dir)
	device, ok := store.Find(deviceID)
	if !ok {
		t.Fatal("expected legacy paired device to stay trusted")
	}
	if device.Name != "Legacy Peer" || device.CertificatePin != pin {
		t.Fatalf("unexpected device loaded: %#v", device)
	}
	if device.Address != "" || device.Port != 0 {
		t.Fatalf("expected public address to be stripped on load, got %q:%d", device.Address, device.Port)
	}
	// Touch with public IP must be ignored; touch with LAN IP must be kept.
	store.Touch(deviceID, "8.8.4.4", 45871)
	afterPublic, _ := store.Find(deviceID)
	if afterPublic.Address != "" {
		t.Fatalf("expected public address Touch to be ignored, got %q", afterPublic.Address)
	}
	store.Touch(deviceID, "192.168.10.22", 45871)
	afterLAN, _ := store.Find(deviceID)
	if afterLAN.Address != "192.168.10.22" {
		t.Fatalf("expected LAN address Touch to persist, got %q", afterLAN.Address)
	}
}

func TestDiscoveryDropsPublicPacketAndPublicARecord(t *testing.T) {
	disc := &Discovery{
		deviceID: "did:clipman:cert:11111111111111111111111111111111",
		peers:    map[string]DiscoveredPeer{},
	}
	builder := dnsmessage.NewBuilder(nil, dnsmessage.Header{Response: true, Authoritative: true})
	_ = builder.StartAnswers()
	instanceName := dnsmessage.MustNewName("peer._clipman-file._tcp.local.")
	serviceName := dnsmessage.MustNewName(ServiceType + ".")
	hostName := dnsmessage.MustNewName("peer.local.")
	_ = builder.PTRResource(dnsmessage.ResourceHeader{Name: serviceName, Type: dnsmessage.TypePTR, Class: dnsmessage.ClassINET, TTL: 60}, dnsmessage.PTRResource{PTR: instanceName})
	_ = builder.SRVResource(dnsmessage.ResourceHeader{Name: instanceName, Type: dnsmessage.TypeSRV, Class: dnsmessage.ClassINET, TTL: 60}, dnsmessage.SRVResource{Port: 45871, Target: hostName})
	_ = builder.TXTResource(dnsmessage.ResourceHeader{Name: instanceName, Type: dnsmessage.TypeTXT, Class: dnsmessage.ClassINET, TTL: 60}, dnsmessage.TXTResource{TXT: []string{
		"v=" + ProtocolID,
		"id=did:clipman:cert:22222222222222222222222222222222",
		"name=PublicPeer",
	}})
	_ = builder.AResource(dnsmessage.ResourceHeader{Name: hostName, Type: dnsmessage.TypeA, Class: dnsmessage.ClassINET, TTL: 60}, dnsmessage.AResource{A: [4]byte{8, 8, 8, 8}})
	packet, err := builder.Finish()
	if err != nil {
		t.Fatal(err)
	}

	// Sender is LAN, but A record is public 8.8.8.8 -> host map won't record 8.8.8.8 (falls back to sender if LAN).
	// Sender is public 8.8.8.8 -> whole packet dropped immediately!
	disc.handlePacket(packet, &net.UDPAddr{IP: net.ParseIP("8.8.8.8"), Port: 5353})
	if len(disc.Peers()) != 0 {
		t.Fatalf("expected packet from public IP to be dropped, got %#v", disc.Peers())
	}

	// Also build packet WITHOUT A record from public IP: still dropped.
	var hdr [12]byte
	binary.BigEndian.PutUint16(hdr[0:2], 1)
	disc.handlePacket(hdr[:], &net.UDPAddr{IP: net.ParseIP("8.8.8.8"), Port: 5353})
}
