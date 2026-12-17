package filetransfer

import (
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"net"
	"sort"
	"strings"
	"sync"
	"time"

	"golang.org/x/net/dns/dnsmessage"
	"golang.org/x/net/ipv4"
)

const (
	// MdnsPort is the standard multicast DNS port used by the desktop clients.
	MdnsPort = 5353
	// DiscoveryFallbackPort is the project-specific fallback used where 5353 is taken.
	DiscoveryFallbackPort = 5399
	// ServiceDomain completes the service type into a DNS name.
	ServiceDomain = "local"
)

// DiscoveredPeer is a device advertising the file clipboard on the LAN.
type DiscoveredPeer struct {
	DeviceID  string
	Name      string
	Address   string
	Port      int
	Instance  string
	Protocol  string
	LastSeen  time.Time
}

// Discovery announces this device and listens for the others. It speaks the same DNS packets as
// the desktop client: PTR, SRV, TXT (v, id, name) and A records under _clipman-file._tcp.local.
type Discovery struct {
	mu        sync.Mutex
	socket    *ipv4.PacketConn
	peers     map[string]DiscoveredPeer
	deviceID  string
	nameFunc  func() string
	port      int
	stop      chan struct{}
	stopped   bool
	onChange  func()
}

// discoveryGroup is the IPv4 multicast group used by mDNS.
var discoveryGroup = &net.UDPAddr{IP: net.IPv4(224, 0, 0, 251)}

// NewDiscovery binds the discovery socket. Binding 5399 first mirrors the desktop client, which
// prefers the project port and falls back to 5353 when another mDNS responder is running.
func NewDiscovery(servicePort int, deviceID string, nameFunc func() string) (*Discovery, error) {
	var socket *ipv4.PacketConn
	var err error
	for _, port := range []int{DiscoveryFallbackPort, MdnsPort, 0} {
		var conn net.PacketConn
		conn, err = net.ListenPacket("udp4", fmt.Sprintf("0.0.0.0:%d", port))
		if err == nil {
			socket = ipv4.NewPacketConn(conn)
			break
		}
	}
	if err != nil {
		return nil, err
	}
	_ = socket.SetMulticastTTL(255)
	_ = socket.SetMulticastLoopback(true)
	_ = socket.SetControlMessage(ipv4.FlagDst|ipv4.FlagInterface, true)
	// Join on every multicast-capable IPv4 interface: machines with WSL, VPN or virtual adapters
	// otherwise receive only on whichever route the kernel happens to pick.
	if interfaces, err := net.Interfaces(); err == nil {
		for index := range interfaces {
			iface := interfaces[index]
			if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 || iface.Flags&net.FlagMulticast == 0 {
				continue
			}
			_ = socket.JoinGroup(&iface, discoveryGroup)
		}
	}
	return &Discovery{
		socket:   socket,
		peers:    map[string]DiscoveredPeer{},
		deviceID: deviceID,
		nameFunc: nameFunc,
		port:     servicePort,
		stop:     make(chan struct{}),
	}, nil
}

// SetOnChange registers a callback fired when the peer list changes.
func (d *Discovery) SetOnChange(callback func()) {
	d.mu.Lock()
	d.onChange = callback
	d.mu.Unlock()
}

// Start begins answering queries and announcing this device.
func (d *Discovery) Start() {
	go d.receiveLoop()
	go d.announceLoop()
}

// Stop closes the socket and ends both loops.
func (d *Discovery) Stop() {
	d.mu.Lock()
	if d.stopped {
		d.mu.Unlock()
		return
	}
	d.stopped = true
	close(d.stop)
	d.mu.Unlock()
	_ = d.socket.Close()
}

// Peers returns a snapshot ordered by name.
func (d *Discovery) Peers() []DiscoveredPeer {
	d.mu.Lock()
	defer d.mu.Unlock()
	list := make([]DiscoveredPeer, 0, len(d.peers))
	for _, peer := range d.peers {
		list = append(list, peer)
	}
	sort.Slice(list, func(i, j int) bool { return strings.ToLower(list[i].Name) < strings.ToLower(list[j].Name) })
	return list
}

// Find locates a peer by device id.
func (d *Discovery) Find(deviceID string) (DiscoveredPeer, bool) {
	d.mu.Lock()
	defer d.mu.Unlock()
	peer, ok := d.peers[deviceID]
	return peer, ok
}

func (d *Discovery) announceLoop() {
	ticker := time.NewTicker(30 * time.Second)
	defer ticker.Stop()
	queryTicker := time.NewTicker(15 * time.Second)
	defer queryTicker.Stop()
	d.announce(0)
	d.probe()
	for {
		select {
		case <-d.stop:
			return
		case <-ticker.C:
			d.announce(0)
		case <-queryTicker.C:
			d.probe()
			d.expire()
		}
	}
}

func (d *Discovery) receiveLoop() {
	buffer := make([]byte, 9000)
	for {
		_ = d.socket.SetReadDeadline(time.Now().Add(2 * time.Second))
		count, _, from, err := d.socket.ReadFrom(buffer)
		if err != nil {
			select {
			case <-d.stop:
				return
			default:
			}
			if errors.Is(err, net.ErrClosed) {
				return
			}
			continue
		}
		if count < 12 {
			continue
		}
		packet := append([]byte(nil), buffer[:count]...)
		d.handlePacket(packet, from)
	}
}

func (d *Discovery) handlePacket(packet []byte, from net.Addr) {
	udp, ok := from.(*net.UDPAddr)
	if !ok || udp.IP == nil || !IsLocalNetworkIP(udp.IP) {
		return
	}
	address := udp.IP.String()
	var parser dnsmessage.Parser
	header, err := parser.Start(packet)
	if err != nil {
		return
	}
	if err := parser.SkipAllQuestions(); err != nil {
		return
	}
	ptrTargets := []string{}
	services := map[string]struct {
		host string
		port int
	}{}
	texts := map[string]map[string]string{}
	hosts := map[string]string{}
	for {
		answer, err := parser.Answer()
		if err != nil {
			break
		}
		d.readRecord(answer, address, &ptrTargets, services, texts, hosts)
	}
	for {
		additional, err := parser.Additional()
		if err != nil {
			break
		}
		d.readRecord(additional, address, &ptrTargets, services, texts, hosts)
	}
	if len(ptrTargets) == 0 && len(services) == 0 {
		return
	}
	changed := false
	now := time.Now()
	for instance := range services {
		if !strings.Contains(strings.ToLower(instance), strings.ToLower(ServiceType)) {
			continue
		}
		if !containsInstance(ptrTargets, instance) {
			ptrTargets = append(ptrTargets, instance)
		}
	}
	for _, instance := range ptrTargets {
		service, ok := services[instance]
		if !ok {
			continue
		}
		txt := texts[instance]
		protocol := ""
		deviceID := ""
		name := ""
		if txt != nil {
			protocol = txt["v"]
			deviceID = txt["id"]
			name = txt["name"]
		}
		if protocol != "" && protocol != ProtocolID {
			continue
		}
		if deviceID == "" || equalFold(deviceID, d.deviceID) {
			continue
		}
		hostAddress := hosts[service.host]
		if hostAddress == "" {
			hostAddress = address
		}
		if !IsLocalNetworkAddress(hostAddress) || service.port <= 0 {
			continue
		}
		if name == "" {
			name = strings.TrimSuffix(instance, serviceInstanceSuffix())
			name = strings.TrimSuffix(name, ".")
		}
		d.mu.Lock()
		previous, existed := d.peers[deviceID]
		d.peers[deviceID] = DiscoveredPeer{DeviceID: deviceID, Name: name, Address: hostAddress, Port: service.port, Instance: instance, Protocol: protocol, LastSeen: now}
		changed = changed || !existed || previous.Address != hostAddress || previous.Port != service.port || previous.Name != name
		d.mu.Unlock()
	}
	if !header.Response {
		// A question, not an announcement: answer it so the other device learns our record.
		d.announce(uint16(header.ID))
	}
	if changed {
		d.notify()
	}
}

func (d *Discovery) readRecord(record dnsmessage.Resource, fallback string, ptrTargets *[]string, services map[string]struct {
	host string
	port int
}, texts map[string]map[string]string, hosts map[string]string) {
	name := record.Header.Name.String()
	switch body := record.Body.(type) {
	case *dnsmessage.PTRResource:
		*ptrTargets = append(*ptrTargets, body.PTR.String())
	case *dnsmessage.SRVResource:
		services[name] = struct {
			host string
			port int
		}{host: body.Target.String(), port: int(body.Port)}
	case *dnsmessage.TXTResource:
		values := map[string]string{}
		for _, text := range body.TXT {
			part := string(text)
			if index := strings.Index(part, "="); index > 0 {
				values[part[:index]] = part[index+1:]
			}
		}
		texts[name] = values
	case *dnsmessage.AResource:
		ip := net.IP(body.A[:])
		if IsLocalNetworkIP(ip) {
			hosts[name] = ip.String()
		}
	}
}

func (d *Discovery) expire() {
	deadline := time.Now().Add(-3 * time.Minute)
	changed := false
	d.mu.Lock()
	for id, peer := range d.peers {
		if peer.LastSeen.Before(deadline) {
			delete(d.peers, id)
			changed = true
		}
	}
	d.mu.Unlock()
	if changed {
		d.notify()
	}
}

func (d *Discovery) notify() {
	d.mu.Lock()
	callback := d.onChange
	d.mu.Unlock()
	if callback != nil {
		callback()
	}
}

func serviceName() string {
	return ServiceType + "." + ServiceDomain + "."
}

func serviceInstanceSuffix() string {
	return "." + ServiceType + "." + ServiceDomain + "."
}

func safeInstanceName(name string) string {
	value := strings.TrimSpace(name)
	if value == "" {
		value = "Paxclip"
	}
	value = strings.NewReplacer(".", "-", "\\", "-", "/", "-").Replace(value)
	if len([]rune(value)) > 48 {
		value = string([]rune(value)[:48])
	}
	return value
}

func (d *Discovery) announce(id uint16) {
	name := "Paxclip"
	if d.nameFunc != nil {
		name = d.nameFunc()
	}
	safe := safeInstanceName(name)
	instance := safe + serviceInstanceSuffix()
	host := strings.ToLower(safe + "-Paxclip.local.")
	address := localAddress()
	packet, err := buildAnnouncement(id, instance, host, d.port, d.deviceID, safe, address)
	if err != nil {
		return
	}
	d.sendEverywhere(packet)
}

func (d *Discovery) probe() {
	packet, err := buildQuery(0)
	if err != nil {
		return
	}
	d.sendEverywhere(packet)
}

func (d *Discovery) sendEverywhere(packet []byte) {
	_, _ = d.socket.WriteTo(packet, nil, discoveryGroup)
	fallback := &net.UDPAddr{IP: discoveryGroup.IP, Port: DiscoveryFallbackPort}
	_, _ = d.socket.WriteTo(packet, nil, fallback)
	broadcast := &net.UDPAddr{IP: net.IPv4bcast, Port: DiscoveryFallbackPort}
	_, _ = d.socket.WriteTo(packet, nil, broadcast)
	interfaces, err := net.Interfaces()
	if err != nil {
		return
	}
	for index := range interfaces {
		iface := interfaces[index]
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		for _, addr := range addrs {
			ipNet, ok := addr.(*net.IPNet)
			if !ok || ipNet.IP.To4() == nil {
				continue
			}
			conn, err := net.ListenPacket("udp4", net.JoinHostPort(ipNet.IP.String(), "0"))
			if err != nil {
				continue
			}
			sender := ipv4.NewPacketConn(conn)
			_ = sender.SetMulticastInterface(&iface)
			_ = sender.SetMulticastTTL(255)
			_, _ = sender.WriteTo(packet, nil, discoveryGroup)
			_, _ = sender.WriteTo(packet, nil, &net.UDPAddr{IP: discoveryGroup.IP, Port: DiscoveryFallbackPort})
			if directed := directedBroadcast(ipNet); directed != nil {
				_, _ = sender.WriteTo(packet, nil, &net.UDPAddr{IP: directed, Port: DiscoveryFallbackPort})
			}
			_ = conn.Close()
		}
	}
}

func directedBroadcast(network *net.IPNet) net.IP {
	ip := network.IP.To4()
	mask := network.Mask
	if ip == nil || len(mask) != 4 {
		return nil
	}
	result := make(net.IP, 4)
	for index := 0; index < 4; index++ {
		result[index] = ip[index] | ^mask[index]
	}
	return result
}

func localAddress() net.IP {
	if conn, err := net.Dial("udp4", "192.0.2.1:9"); err == nil {
		address := conn.LocalAddr().(*net.UDPAddr).IP
		conn.Close()
		if address.To4() != nil && !address.IsLoopback() && IsLocalNetworkIP(address) {
			return address
		}
	}
	// Offline machines have no default route; fall back to the first usable local-network interface address.
	if interfaces, err := net.Interfaces(); err == nil {
		for _, iface := range interfaces {
			if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
				continue
			}
			addrs, err := iface.Addrs()
			if err != nil {
				continue
			}
			for _, addr := range addrs {
				if ipNet, ok := addr.(*net.IPNet); ok && ipNet.IP.To4() != nil && IsLocalNetworkIP(ipNet.IP) {
					return ipNet.IP
				}
			}
		}
	}
	return nil
}

func containsInstance(list []string, value string) bool {
	for _, item := range list {
		if strings.EqualFold(item, value) {
			return true
		}
	}
	return false
}

func buildQuery(id uint16) ([]byte, error) {
	name, err := dnsmessage.NewName(serviceName())
	if err != nil {
		return nil, err
	}
	builder := dnsmessage.NewBuilder(nil, dnsmessage.Header{ID: id, RecursionDesired: false})
	builder.EnableCompression()
	if err := builder.StartQuestions(); err != nil {
		return nil, err
	}
	if err := builder.Question(dnsmessage.Question{Name: name, Type: dnsmessage.TypePTR, Class: dnsmessage.ClassINET | 0x8000}); err != nil {
		return nil, err
	}
	return builder.Finish()
}

func buildAnnouncement(id uint16, instance, host string, port int, deviceID, name string, address net.IP) ([]byte, error) {
	service, err := dnsmessage.NewName(serviceName())
	if err != nil {
		return nil, err
	}
	instanceName, err := dnsmessage.NewName(instance)
	if err != nil {
		return nil, err
	}
	hostName, err := dnsmessage.NewName(host)
	if err != nil {
		return nil, err
	}
	builder := dnsmessage.NewBuilder(nil, dnsmessage.Header{ID: id, Response: true, Authoritative: true})
	builder.EnableCompression()
	if err := builder.StartAnswers(); err != nil {
		return nil, err
	}
	header := func(name dnsmessage.Name) dnsmessage.ResourceHeader {
		return dnsmessage.ResourceHeader{Name: name, Class: dnsmessage.ClassINET, TTL: 120}
	}
	if err := builder.PTRResource(header(service), dnsmessage.PTRResource{PTR: instanceName}); err != nil {
		return nil, err
	}
	if err := builder.SRVResource(header(instanceName), dnsmessage.SRVResource{Priority: 0, Weight: 0, Port: uint16(port), Target: hostName}); err != nil {
		return nil, err
	}
	txt := []string{"v=" + ProtocolID, "id=" + deviceID, "name=" + name}
	if err := builder.TXTResource(header(instanceName), dnsmessage.TXTResource{TXT: txt}); err != nil {
		return nil, err
	}
	if ipv4 := address.To4(); ipv4 != nil {
		if err := builder.StartAdditionals(); err != nil {
			return nil, err
		}
		var raw [4]byte
		copy(raw[:], ipv4)
		if err := builder.AResource(header(hostName), dnsmessage.AResource{A: raw}); err != nil {
			return nil, err
		}
	}
	return builder.Finish()
}

// encodeID is kept for tests that compare packet ids with the desktop client.
func encodeID(id uint16) []byte {
	var raw [2]byte
	binary.BigEndian.PutUint16(raw[:], id)
	return raw[:]
}

// queryDeviceName is used by callers that only need the service's human name.
func queryDeviceName() string {
	return serviceName()
}

// ListenContext is a small helper used by the service to probe on demand without blocking.
func (d *Discovery) Probe(ctx context.Context) {
	select {
	case <-ctx.Done():
		return
	default:
		d.probe()
	}
}
