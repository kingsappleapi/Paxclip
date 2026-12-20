package filetransfer

import (
	"context"
	"crypto/tls"
	"errors"
	"net"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
	"unicode/utf8"
)

// Settings is the file-transfer configuration owned by the graphical application.
type Settings struct {
	Enabled        bool
	DeviceName     string
	AutoReceive    bool
	SyncText       bool
	CacheMaxBytes  int64
	RetentionHours int
	MaxConcurrent  int
	// AllowUnpairedOffers lets a device that is not paired offer files at all (ADR-012). It is off
	// by default on every platform.
	AllowUnpairedOffers bool
	// UnpairedHintShown records that the one-time explanation was already displayed.
	UnpairedHintShown bool
}

// DefaultSettings mirrors the desktop client defaults: receiving is on, text sync is on.
func DefaultSettings() Settings {
	return Settings{Enabled: true, AutoReceive: true, SyncText: true, CacheMaxBytes: 2 * 1024 * 1024 * 1024, RetentionHours: 24, MaxConcurrent: 2}
}

// DeviceView is one row in the devices window.
type DeviceView struct {
	DeviceID       string `json:"device_id"`
	Name           string `json:"name"`
	Address        string `json:"address"`
	Port           int    `json:"port"`
	Paired         bool   `json:"paired"`
	Online         bool   `json:"online"`
	Preferred      bool   `json:"preferred"`
	LastSeenUnixMs int64  `json:"last_seen_unix_ms"`
}

// Activity is one queued, running or finished transfer.
type Activity struct {
	ID               string `json:"id"`
	Direction        string `json:"direction"`
	// Delivery is "clipboard" (the default v1 path) or "direct" (file-transfer/2 straight to a
	// folder). It decides what COMPLETED means and whether the clipboard still owes an update.
	Delivery         string `json:"delivery"`
	State            string `json:"state"`
	PeerID           string `json:"peer_id"`
	PeerName         string `json:"peer_name"`
	Summary          string `json:"summary"`
	Payload          string `json:"payload"`
	CurrentEntry     string `json:"current_entry,omitempty"`
	Bytes            int64  `json:"bytes"`
	Total            int64  `json:"total"`
	EntriesDone      int    `json:"entries_done"`
	EntriesTotal     int    `json:"entries_total"`
	BytesPerSecond   int64  `json:"bytes_per_second"`
	StartedUnixMs    int64  `json:"started_unix_ms"`
	FinishedUnixMs   int64  `json:"finished_unix_ms,omitempty"`
	Error            string `json:"error,omitempty"`
	ClipboardReady   bool   `json:"clipboard_ready"`
	Paths            []string `json:"paths,omitempty"`
}

// ReceivedEvent asks the graphical application to put a finished transfer on the clipboard.
type ReceivedEvent struct {
	TransferID string   `json:"transfer_id"`
	Payload    string   `json:"payload"`
	Paths      []string `json:"paths"`
	Text       string   `json:"text,omitempty"`
	DeviceID   string   `json:"device_id"`
	DeviceName string   `json:"device_name"`
	Summary    string   `json:"summary"`
}

const (
	maxInboundConnections = 16
	maxInboundPerIP       = 4
	maxPairingAttempts    = 5
	pairingWindowDuration = 60 * time.Second
)

// Service runs discovery, the endpoint and the transfer queue.
type Service struct {
	directory string

	mu          sync.Mutex
	settings    Settings
	identity    *Identity
	trust       *TrustStore
	cache       *Cache
	history     *HistoryStore
	discovery   *Discovery
	listener    net.Listener
	port        int
	activities  map[string]*Activity
	cancels     map[string]chan struct{}
	pendingPair  map[string]chan bool
	pairCode     string
	pairExpires  time.Time
	pairAttempts int
	stopped      bool
	concurrent   chan struct{}
	inboundSlots chan struct{}
	inboundByIP  map[string]int

	onActivity   func(Activity)
	onReceived   func(ReceivedEvent) bool
	onPairRequest func(PairRequest) bool
	onOffer      func(OfferRequest) *OfferDecision
	onChanged    func()
	onLog        func(string)

	// file-transfer/2 runtime: admission, session grants and the interrupted-part ledger.
	offers  *OfferQueue
	grants  *SessionGrants
	pending *PendingPartsStore

	wg sync.WaitGroup
}

// NewService loads the identity, trust store, cache and history and starts the endpoint.
func NewService(directory string, settings Settings) (*Service, error) {
	absolute, err := filepath.Abs(directory)
	if err != nil {
		return nil, err
	}
	if settings.CacheMaxBytes <= 0 || settings.RetentionHours <= 0 || settings.MaxConcurrent <= 0 {
		defaults := DefaultSettings()
		if settings.CacheMaxBytes <= 0 {
			settings.CacheMaxBytes = defaults.CacheMaxBytes
		}
		if settings.RetentionHours <= 0 {
			settings.RetentionHours = defaults.RetentionHours
		}
		if settings.MaxConcurrent <= 0 {
			settings.MaxConcurrent = defaults.MaxConcurrent
		}
	}
	identity, err := LoadOrCreateIdentity(filepath.Join(absolute, "identity"), settings.DeviceName)
	if err != nil {
		return nil, err
	}
	cache, err := NewCache(filepath.Join(absolute, "cache"))
	if err != nil {
		return nil, err
	}
	service := &Service{
		directory:   absolute,
		settings:    settings,
		identity:    identity,
		trust:       LoadTrustStore(absolute),
		cache:       cache,
		history:     LoadHistory(absolute),
		activities:  map[string]*Activity{},
		cancels:     map[string]chan struct{}{},
		pendingPair:  map[string]chan bool{},
		concurrent:   make(chan struct{}, settings.MaxConcurrent),
		inboundSlots: make(chan struct{}, maxInboundConnections),
		inboundByIP:  map[string]int{},
		offers:      NewOfferQueue(),
		grants:      NewSessionGrants(),
		pending:     NewPendingPartsStore(absolute),
	}
	service.pending.RetentionMilliseconds = int64(settings.RetentionHours) * 3600 * 1000
	service.pending.Load()
	// Interrupted parts from an earlier run may already be past the retention window.
	service.pending.Sweep(service.pending.RetentionMilliseconds, NowUnixMs())
	cache.Configure(settings.CacheMaxBytes, time.Duration(settings.RetentionHours)*time.Hour)
	if settings.Enabled {
		if err := service.startLocked(); err != nil {
			return nil, err
		}
	}
	return service, nil
}

// OnActivity registers a progress callback.
func (s *Service) OnActivity(callback func(Activity)) {
	s.mu.Lock()
	s.onActivity = callback
	s.mu.Unlock()
}

// OnReceived registers the clipboard handler. It may block while the GUI publishes.
func (s *Service) OnReceived(callback func(ReceivedEvent) bool) {
	s.mu.Lock()
	s.onReceived = callback
	s.mu.Unlock()
}

// OnPairRequest registers the approval prompt. It may block while the person decides.
func (s *Service) OnPairRequest(callback func(PairRequest) bool) {
	s.mu.Lock()
	s.onPairRequest = callback
	s.mu.Unlock()
}

// OnChanged registers a devices/activities change callback.
func (s *Service) OnChanged(callback func()) {
	s.mu.Lock()
	s.onChanged = callback
	s.mu.Unlock()
}

// OnLog registers a diagnostic sink.
func (s *Service) OnLog(callback func(string)) {
	s.mu.Lock()
	s.onLog = callback
	s.mu.Unlock()
}

func (s *Service) log(message string) {
	s.mu.Lock()
	sink := s.onLog
	s.mu.Unlock()
	if sink != nil {
		sink(message)
	}
}

func (s *Service) notifyChanged() {
	s.mu.Lock()
	callback := s.onChanged
	s.mu.Unlock()
	if callback != nil {
		callback()
	}
}

// Identity returns the local identity.
func (s *Service) Identity() *Identity {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.identity
}

// SettingsSnapshot returns the active settings.
func (s *Service) SettingsSnapshot() Settings {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.settings
}

// ApplySettings reconfigures the service without losing pairings or history.
func (s *Service) ApplySettings(settings Settings) error {
	s.mu.Lock()
	previous := s.settings
	s.settings = settings
	s.mu.Unlock()
	if settings.DeviceName != "" && settings.DeviceName != previous.DeviceName {
		_ = s.identity.UpdateName(settings.DeviceName)
	}
	s.cache.Configure(settings.CacheMaxBytes, time.Duration(settings.RetentionHours)*time.Hour)
	s.pending.RetentionMilliseconds = int64(settings.RetentionHours) * 3600 * 1000
	if previous.AllowUnpairedOffers && !settings.AllowUnpairedOffers {
		// Turning the switch off drops the session grants immediately, not when they expire.
		s.grants.Clear()
	}
	if !settings.Enabled {
		s.offers.Clear()
	}
	if settings.Enabled && !previous.Enabled {
		s.mu.Lock()
		err := s.startLocked()
		s.mu.Unlock()
		return err
	}
	if !settings.Enabled && previous.Enabled {
		s.mu.Lock()
		s.stopLocked()
		s.mu.Unlock()
	}
	if s.discovery != nil && settings.DeviceName != previous.DeviceName {
		s.restartDiscovery()
	}
	s.notifyChanged()
	return nil
}

func (s *Service) startLocked() error {
	if s.listener != nil {
		return nil
	}
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err == nil {
		// Bind on all interfaces, not loopback: other devices must reach this endpoint.
		listener.Close()
	}
	listener, err = net.Listen("tcp", ":0")
	if err != nil {
		return err
	}
	s.listener = listener
	s.port = listener.Addr().(*net.TCPAddr).Port
	discovery, err := NewDiscovery(s.port, s.identity.DeviceID, func() string {
		s.mu.Lock()
		defer s.mu.Unlock()
		return s.identity.Name
	})
	if err != nil {
		listener.Close()
		s.listener = nil
		return err
	}
	discovery.SetOnChange(s.notifyChanged)
	discovery.Start()
	s.discovery = discovery
	stopped := s.stopped
	_ = stopped
	s.wg.Add(1)
	go func() {
		defer s.wg.Done()
		s.acceptLoop(listener)
	}()
	return nil
}

func (s *Service) stopLocked() {
	if s.listener != nil {
		_ = s.listener.Close()
		s.listener = nil
	}
	if s.discovery != nil {
		s.discovery.Stop()
		s.discovery = nil
	}
}

func (s *Service) restartDiscovery() {
	s.mu.Lock()
	if s.discovery == nil || s.listener == nil {
		s.mu.Unlock()
		return
	}
	discovery := s.discovery
	s.discovery = nil
	port := s.port
	s.mu.Unlock()
	discovery.Stop()
	replacement, err := NewDiscovery(port, s.identity.DeviceID, func() string {
		s.mu.Lock()
		defer s.mu.Unlock()
		return s.identity.Name
	})
	if err != nil {
		return
	}
	replacement.SetOnChange(s.notifyChanged)
	replacement.Start()
	s.mu.Lock()
	s.discovery = replacement
	s.mu.Unlock()
}

// Stop closes the endpoint and discovery sockets.
func (s *Service) Stop() {
	s.mu.Lock()
	if s.stopped {
		s.mu.Unlock()
		return
	}
	s.stopped = true
	s.stopLocked()
	for _, cancel := range s.cancels {
		close(cancel)
	}
	s.cancels = map[string]chan struct{}{}
	s.offers.Clear()
	s.grants.Clear()
	s.mu.Unlock()
	s.wg.Wait()
}

// Port is the listening port, or zero when the endpoint is off.
func (s *Service) Port() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.port
}

// Devices merges paired devices with what discovery currently sees.
func (s *Service) Devices() []DeviceView {
	s.mu.Lock()
	trusted := s.trust.Snapshot()
	var discovered []DiscoveredPeer
	if s.discovery != nil {
		discovered = s.discovery.Peers()
	}
	s.mu.Unlock()
	views := make([]DeviceView, 0, len(trusted)+len(discovered))
	seen := map[string]bool{}
	for _, device := range trusted {
		view := DeviceView{DeviceID: device.DeviceID, Name: device.Name, Address: device.Address, Port: device.Port, Paired: true, Preferred: device.Preferred, LastSeenUnixMs: device.LastSeenUnixMs}
		for _, peer := range discovered {
			if equalFold(peer.DeviceID, device.DeviceID) {
				view.Online = true
				view.Address = peer.Address
				view.Port = peer.Port
				view.LastSeenUnixMs = peer.LastSeen.UnixNano() / int64(time.Millisecond)
				if peer.Name != "" {
					view.Name = peer.Name
				}
				break
			}
		}
		seen[strings.ToLower(device.DeviceID)] = true
		views = append(views, view)
	}
	for _, peer := range discovered {
		if seen[strings.ToLower(peer.DeviceID)] {
			continue
		}
		views = append(views, DeviceView{DeviceID: peer.DeviceID, Name: peer.Name, Address: peer.Address, Port: peer.Port, Online: true, LastSeenUnixMs: peer.LastSeen.UnixNano() / int64(time.Millisecond)})
	}
	sort.Slice(views, func(i, j int) bool {
		if views[i].Paired != views[j].Paired {
			return views[i].Paired
		}
		return strings.ToLower(views[i].Name) < strings.ToLower(views[j].Name)
	})
	return views
}

// Probe asks the network for devices right now.
func (s *Service) Probe() {
	s.mu.Lock()
	discovery := s.discovery
	s.mu.Unlock()
	if discovery != nil {
		discovery.Probe(context.Background())
	}
}

// Activities returns every current and recent activity.
func (s *Service) Activities() []Activity {
	s.mu.Lock()
	defer s.mu.Unlock()
	list := make([]Activity, 0, len(s.activities))
	for _, activity := range s.activities {
		list = append(list, *activity)
	}
	sort.Slice(list, func(i, j int) bool { return list[i].StartedUnixMs > list[j].StartedUnixMs })
	return list
}

func (s *Service) setActivity(activity Activity) {
	s.mu.Lock()
	copy := activity
	s.activities[activity.ID] = &copy
	callback := s.onActivity
	s.mu.Unlock()
	if callback != nil {
		callback(activity)
	}
}

func (s *Service) updateActivity(id string, mutate func(*Activity)) {
	s.mu.Lock()
	activity, ok := s.activities[id]
	if !ok {
		s.mu.Unlock()
		return
	}
	mutate(activity)
	copy := *activity
	callback := s.onActivity
	s.mu.Unlock()
	if callback != nil {
		callback(copy)
	}
}

// QueueFiles starts sending a selection to the preferred or first paired device.
func (s *Service) QueueFiles(paths []string) (string, error) {
	if len(paths) == 0 {
		return "", errors.New("empty_selection")
	}
	target, err := s.preferredDevice()
	if err != nil {
		return "", err
	}
	id := NewTransferID()
	activity := Activity{ID: id, Direction: "send", Delivery: DeliveryClipboard, State: StateCreated, PeerID: target.DeviceID, PeerName: target.Name, Payload: PayloadFiles, StartedUnixMs: NowUnixMs()}
	s.setActivity(activity)
	cancel := make(chan struct{})
	s.mu.Lock()
	s.cancels[id] = cancel
	s.mu.Unlock()
	pathsCopy := append([]string(nil), paths...)
	s.wg.Add(1)
	go func() {
		defer s.wg.Done()
		s.runSend(id, target, func() (*SourceSet, string, string) {
			return BuildFilesSource(s.identity, pathsCopy, DefaultLimits())
		}, cancel)
	}()
	return id, nil
}

// QueueText sends clipboard text to the preferred device when text sync is on.
func (s *Service) QueueText(text string) (string, error) {
	if strings.TrimSpace(text) == "" {
		return "", errors.New("empty_text")
	}
	target, err := s.preferredDevice()
	if err != nil {
		return "", err
	}
	id := NewTransferID()
	activity := Activity{ID: id, Direction: "send", Delivery: DeliveryClipboard, State: StateCreated, PeerID: target.DeviceID, PeerName: target.Name, Payload: PayloadText, Summary: "Clipboard text", StartedUnixMs: NowUnixMs()}
	s.setActivity(activity)
	cancel := make(chan struct{})
	s.mu.Lock()
	s.cancels[id] = cancel
	s.mu.Unlock()
	s.wg.Add(1)
	go func() {
		defer s.wg.Done()
		s.runSend(id, target, func() (*SourceSet, string, string) {
			return BuildTextSource(s.identity, text, filepath.Join(s.cache.Root(), "outgoing"), DefaultLimits())
		}, cancel)
	}()
	return id, nil
}

func (s *Service) preferredDevice() (PairedDevice, error) {
	s.mu.Lock()
	devices := s.trust.Snapshot()
	var discovered []DiscoveredPeer
	if s.discovery != nil {
		discovered = s.discovery.Peers()
	}
	s.mu.Unlock()
	if len(devices) == 0 {
		return PairedDevice{}, errors.New("no_paired_device")
	}
	var target *PairedDevice
	for index := range devices {
		if devices[index].Preferred {
			target = &devices[index]
			break
		}
	}
	if target == nil {
		target = &devices[0]
	}
	chosen := *target
	for _, peer := range discovered {
		if equalFold(peer.DeviceID, chosen.DeviceID) {
			chosen.Address = peer.Address
			chosen.Port = peer.Port
			chosen.Name = defaultIfEmpty(peer.Name, chosen.Name)
			break
		}
	}
	if !IsLocalNetworkAddress(chosen.Address) || chosen.Port <= 0 {
		return PairedDevice{}, errors.New("device_unreachable")
	}
	return chosen, nil
}

func (s *Service) runSend(id string, target PairedDevice, build func() (*SourceSet, string, string), cancel chan struct{}) {
	s.concurrent <- struct{}{}
	defer func() { <-s.concurrent }()
	s.updateActivity(id, func(activity *Activity) { activity.State = StateTransferring })
	source, reason, message := build()
	if source != nil && source.Manifest != nil {
		s.updateActivity(id, func(activity *Activity) {
			activity.Summary = source.Manifest.DescribeSummary()
			activity.Total = source.Manifest.TotalBytes
			activity.EntriesTotal = source.Manifest.TotalFiles
		})
	}
	if reason != "" {
		s.finishActivity(id, StateFailed, reason, message, nil)
		return
	}
	defer func() {
		for _, path := range source.Temporary {
			_ = os.Remove(path)
		}
	}()
	started := time.Now()
	result := SendSource(context.Background(), s.identity, target, source, cancel, func(progress SendProgress) {
		s.updateActivity(id, func(activity *Activity) {
			activity.Bytes = progress.Sent
			activity.CurrentEntry = progress.EntryName
			activity.BytesPerSecond = progress.BytesPerSecond
			activity.EntriesDone = progress.EntryIndex
			activity.State = StateTransferring
		})
	})
	finished := NowUnixMs()
	if result.Succeeded {
		_ = started
		s.updateActivity(id, func(activity *Activity) {
			activity.Bytes = result.BytesSent
			activity.BytesPerSecond = result.PeakBytesPerSecond
			activity.CurrentEntry = ""
		})
		s.finishActivity(id, StateCompleted, "", result.Message, source.Manifest)
		return
	}
	state := StateFailed
	if result.Reason == "cancelled" {
		state = StateCancelled
	}
	s.finishActivityAt(id, state, result.Reason, result.Message, source.Manifest, finished)
}

func (s *Service) finishActivity(id, state, reason, message string, manifest *Manifest) {
	s.finishActivityAt(id, state, reason, message, manifest, NowUnixMs())
}

func (s *Service) finishActivityAt(id, state, reason, message string, manifest *Manifest, finished int64) {
	var summary, payload string
	var entries int
	var total int64
	if manifest != nil {
		summary = manifest.DescribeSummary()
		payload = manifest.Payload
		entries = manifest.TotalFiles
		total = manifest.TotalBytes
	}
	s.mu.Lock()
	activity, ok := s.activities[id]
	if !ok {
		s.mu.Unlock()
		return
	}
	activity.State = state
	activity.FinishedUnixMs = finished
	if reason != "" {
		activity.Error = reason + ": " + message
	}
	if manifest != nil {
		activity.Summary = summary
		activity.EntriesTotal = entries
		if state == StateCompleted {
			activity.EntriesDone = entries
			activity.Bytes = total
		}
	}
	snapshot := *activity
	delete(s.cancels, id)
	callback := s.onActivity
	s.mu.Unlock()
	s.history.Add(HistoryEntry{ID: id, Direction: snapshot.Direction, DeviceID: snapshot.PeerID, DeviceName: snapshot.PeerName, Summary: snapshot.Summary, Payload: payload, State: state, Reason: reason, Message: message, Bytes: snapshot.Bytes, Entries: entries, StartedUnixMs: snapshot.StartedUnixMs, FinishedUnixMs: finished})
	if callback != nil {
		callback(snapshot)
	}
}

// Cancel stops one queued or running transfer.
func (s *Service) Cancel(id string) bool {
	s.mu.Lock()
	cancel, ok := s.cancels[id]
	if ok {
		close(cancel)
		delete(s.cancels, id)
	}
	s.mu.Unlock()
	return ok
}

// History returns finished transfers.
func (s *Service) History() []HistoryEntry {
	return s.history.List()
}

// ClearHistory removes the local transfer log; received files stay.
func (s *Service) ClearHistory() {
	s.history.Clear()
}

// CacheUsage reports received bytes and task folders.
func (s *Service) CacheUsage() (int64, int) {
	return s.cache.TaskUsage()
}

// ClearCache deletes received files that no transfer is using.
func (s *Service) ClearCache() error {
	return s.cache.Clear(map[string]bool{})
}

// BeginPairing opens a 60-second window and returns the six-digit code.
func (s *Service) BeginPairing() (string, int64, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.listener == nil {
		return "", 0, errors.New("file_transfer_disabled")
	}
	code, err := NewPairingCode()
	if err != nil {
		return "", 0, errors.New("pairing_rng_failed")
	}
	s.pairCode = code
	s.pairExpires = time.Now().Add(pairingWindowDuration)
	s.pairAttempts = 0
	return code, s.pairExpires.UnixNano() / int64(time.Millisecond), nil
}

// EndPairing closes the window immediately.
func (s *Service) EndPairing() {
	s.mu.Lock()
	s.pairCode = ""
	s.pairExpires = time.Time{}
	s.pairAttempts = 0
	s.mu.Unlock()
}

// PairingState reports whether a code window is open.
func (s *Service) PairingState() (bool, int64) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.pairCode == "" || time.Now().After(s.pairExpires) {
		return false, 0
	}
	return true, s.pairExpires.UnixNano() / int64(time.Millisecond)
}

func (s *Service) currentPairCode() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.pairCode == "" || time.Now().After(s.pairExpires) {
		return ""
	}
	return s.pairCode
}

// PairWithAddress pairs using a code shown on the other device.
func (s *Service) PairWithAddress(address string, port int, code string) PairingResult {
	if port <= 0 {
		port = 45871
	}
	resolved, err := ResolveLocalNetworkHost(context.Background(), address)
	if err != nil {
		return PairingResult{Reason: "non_local_address", Message: "Only local network addresses are allowed."}
	}
	result := PairWithCode(s.identity, resolved.String(), port, code)
	if result.Succeeded {
		_ = s.trust.Upsert(PairedDevice{DeviceID: result.DeviceID, Name: result.DeviceName, CertificatePin: result.CertificatePin, Address: resolved.String(), Port: port})
		s.notifyChanged()
	}
	return result
}

// RequestPair asks a discovered device to show its approval prompt.
func (s *Service) RequestPair(deviceID string) PairingResult {
	s.mu.Lock()
	trusted, paired := s.trust.Find(deviceID)
	var peer DiscoveredPeer
	found := false
	if s.discovery != nil {
		peer, found = s.discovery.Find(deviceID)
	}
	port := s.port
	name := s.identity.Name
	s.mu.Unlock()
	if paired {
		return PairingResult{Succeeded: true, AlreadyPaired: true, DeviceID: trusted.DeviceID, DeviceName: trusted.Name, CertificatePin: trusted.CertificatePin}
	}
	if !found {
		return PairingResult{Reason: "device_not_found", Message: "That device is not visible on this network right now."}
	}
	if !IsLocalNetworkAddress(peer.Address) {
		return PairingResult{Reason: "non_local_address", Message: "Only local network addresses are allowed."}
	}
	result := RequestPairing(s.identity, peer.Address, peer.Port, peer.DeviceID, "", port, nil)
	if result.Succeeded {
		_ = s.trust.Upsert(PairedDevice{DeviceID: result.DeviceID, Name: result.DeviceName, CertificatePin: result.CertificatePin, Address: peer.Address, Port: peer.Port})
		s.notifyChanged()
		_ = name
	}
	return result
}

// DecidePairRequest answers a pending prompt.
func (s *Service) DecidePairRequest(id string, approve bool) {
	s.mu.Lock()
	channel, ok := s.pendingPair[id]
	if ok {
		delete(s.pendingPair, id)
	}
	s.mu.Unlock()
	if ok {
		channel <- approve
	}
}

// Forget unpairs a device.
func (s *Service) Forget(deviceID string) error {
	err := s.trust.Remove(deviceID)
	s.notifyChanged()
	return err
}

// Prefer marks the default send target.
func (s *Service) Prefer(deviceID string) error {
	err := s.trust.Prefer(deviceID)
	s.notifyChanged()
	return err
}

// SetClipboardReady records the GUI's publish result for a received transfer.
func (s *Service) SetClipboardReady(transferID string, ready bool) {
	if !ready {
		return
	}
	s.history.MarkClipboardReady(transferID)
	s.updateActivity(transferID, func(activity *Activity) {
		activity.State = StateClipboardReady
		activity.ClipboardReady = true
	})
}

// Status summarizes the feature for the preferences page.
func (s *Service) Status() map[string]any {
	s.mu.Lock()
	enabled := s.settings.Enabled
	port := s.port
	pairing := s.pairCode != "" && time.Now().Before(s.pairExpires)
	pairExpires := int64(0)
	if pairing {
		pairExpires = s.pairExpires.UnixNano() / int64(time.Millisecond)
	}
	deviceID := s.identity.DeviceID
	name := s.identity.Name
	paired := len(s.trust.Snapshot())
	allowUnpaired := s.settings.AllowUnpairedOffers
	s.mu.Unlock()
	bytes, tasks := s.cache.TaskUsage()
	return map[string]any{
		"enabled":              enabled,
		"port":                 port,
		"pairing":              pairing,
		"pair_expires_ms":      pairExpires,
		"device_id":            deviceID,
		"device_name":          name,
		"paired_count":         paired,
		"allow_unpaired_offers": allowUnpaired,
		"offers_pending":        s.offers.Pending(),
		"pending_parts":         len(s.pending.Records()),
		"protocols":             []string{ProtocolID, ProtocolIDV2},
		"cache_bytes":           bytes,
		"cache_tasks":           tasks,
		"history_path":          s.history.HistoryPath(),
		"cache_path":            s.cache.Root(),
	}
}

func (s *Service) acceptLoop(listener net.Listener) {
	for {
		raw, err := listener.Accept()
		if err != nil {
			return
		}
		tcpAddr, ok := raw.RemoteAddr().(*net.TCPAddr)
		if !ok || !IsLocalNetworkIP(tcpAddr.IP) {
			_ = raw.Close()
			continue
		}
		host := tcpAddr.IP.String()
		if !s.tryAcquireInbound(host) {
			_ = raw.Close()
			continue
		}
		s.wg.Add(1)
		go func(connection net.Conn, remoteHost string) {
			defer s.wg.Done()
			defer s.releaseInbound(remoteHost)
			s.handleInbound(connection)
		}(raw, host)
	}
}

func (s *Service) tryAcquireInbound(host string) bool {
	if s.inboundSlots != nil {
		select {
		case s.inboundSlots <- struct{}{}:
		default:
			return false
		}
	}
	s.mu.Lock()
	if s.inboundByIP == nil {
		s.inboundByIP = map[string]int{}
	}
	if s.inboundByIP[host] >= maxInboundPerIP {
		s.mu.Unlock()
		if s.inboundSlots != nil {
			<-s.inboundSlots
		}
		return false
	}
	s.inboundByIP[host]++
	s.mu.Unlock()
	return true
}

func (s *Service) releaseInbound(host string) {
	s.mu.Lock()
	if s.inboundByIP != nil {
		if s.inboundByIP[host] <= 1 {
			delete(s.inboundByIP, host)
		} else {
			s.inboundByIP[host]--
		}
	}
	s.mu.Unlock()
	if s.inboundSlots != nil {
		<-s.inboundSlots
	}
}

func (s *Service) handleInbound(raw net.Conn) {
	defer raw.Close()
	if tcpAddr, ok := raw.RemoteAddr().(*net.TCPAddr); ok {
		if !IsLocalNetworkIP(tcpAddr.IP) {
			return
		}
	} else {
		return
	}
	conn := tls.Server(raw, ServerTLS(s.identity))
	_ = conn.SetDeadline(time.Now().Add(20 * time.Second))
	if err := conn.Handshake(); err != nil {
		return
	}
	_ = conn.SetDeadline(time.Now().Add(2 * time.Minute))
	frame, err := ReadFrame(conn)
	if err != nil || frame.Type != FrameHello {
		return
	}
	var hello Hello
	if err := DecodeControl(frame, &hello); err != nil {
		return
	}
	peerCertificate := PeerCertificate(conn)
	if peerCertificate == nil {
		return
	}
	peerPin := PinOfCertificate(peerCertificate)
	peerID := DeviceIDFor(peerPin)
	peerAddress := ""
	if address, ok := raw.RemoteAddr().(*net.TCPAddr); ok {
		peerAddress = address.IP.String()
	}
	// The protocol string decides the shape of the whole connection, so it is checked before any
	// other field: an unknown protocol is answered in its own version, not in v1 vocabulary.
	switch hello.Protocol {
	case ProtocolIDV2:
		if hello.Mode != ModeOffer {
			_ = WriteControl(conn, FrameHelloAck, HelloAck{Protocol: ProtocolIDV2, OK: false, Reason: "unsupported_mode", Message: "This device only understands a file offer on this protocol."})
			return
		}
		s.handleOffer(conn, hello, peerPin, peerID, peerAddress)
		return
	case "", ProtocolID:
	default:
		_ = WriteControl(conn, FrameHelloAck, HelloAck{Protocol: ProtocolID, OK: false, Reason: "unsupported_protocol", Message: "This device runs a different file-transfer protocol."})
		return
	}
	switch hello.Mode {
	case ModePair:
		s.mu.Lock()
		code := s.pairCode
		open := code != "" && time.Now().Before(s.pairExpires) && s.pairAttempts < maxPairingAttempts
		if !open {
			s.pairCode = ""
			s.pairExpires = time.Time{}
			s.pairAttempts = 0
		}
		s.mu.Unlock()
		if !open {
			_ = WriteControl(conn, FrameHelloAck, HelloAck{Protocol: ProtocolID, OK: false, Reason: "pairing_closed", Message: "The pairing window on this device has closed."})
			return
		}
		result := AcceptPairingCode(conn, hello, s.identity, code, peerCertificate)
		if result.Succeeded {
			s.rememberPairing(result, peerAddress)
			s.mu.Lock()
			s.pairCode = ""
			s.pairExpires = time.Time{}
			s.pairAttempts = 0
			s.mu.Unlock()
		} else {
			s.mu.Lock()
			s.pairAttempts++
			if s.pairAttempts >= maxPairingAttempts {
				s.pairCode = ""
				s.pairExpires = time.Time{}
				s.pairAttempts = 0
			}
			s.mu.Unlock()
		}
	case ModePairRequest:
		s.mu.Lock()
		approver := s.onPairRequest
		s.mu.Unlock()
		if approver == nil {
			_ = WriteControl(conn, FrameHelloAck, HelloAck{Protocol: ProtocolID, OK: false, Reason: "pair_required", Message: "This device does not accept pairing requests right now."})
			return
		}
		requestID := NewTransferID()
		s.log("pair request from " + hello.DeviceName)
		// The approver both prompts the person and returns their decision.
		result := AcceptPairRequest(conn, hello, s.identity, peerCertificate, peerAddress, func(request PairRequest) bool {
			return approver(request)
		})
		_ = requestID
		if result.Succeeded {
			s.rememberPairing(result, peerAddress)
		}
	case ModeSend:
		s.handleSend(conn, hello, peerPin, peerID, peerAddress)
	default:
		_ = WriteControl(conn, FrameHelloAck, HelloAck{Protocol: ProtocolID, OK: false, Reason: "unsupported_mode", Message: "This device does not understand that request."})
	}
}

func (s *Service) rememberPairing(result PairingResult, address string) {
	device := PairedDevice{
		DeviceID:       result.DeviceID,
		Name:           defaultIfEmpty(result.DeviceName, "Paxclip device"),
		CertificatePin: result.CertificatePin,
		Address:        address,
		Port:           result.PeerPort,
	}
	if result.PeerPort <= 0 {
		if peer, ok := s.discovery.Find(result.DeviceID); ok {
			device.Address = peer.Address
			device.Port = peer.Port
		}
	}
	if device.CertificatePin == "" {
		return
	}
	if err := s.trust.Upsert(device); err != nil {
		s.log("could not store pairing: " + err.Error())
		return
	}
	s.notifyChanged()
}

func (s *Service) handleSend(conn *tls.Conn, hello Hello, peerPin, peerID, peerAddress string) {
	trusted, paired := s.trust.Find(peerID)
	if !paired || !equalFold(trusted.CertificatePin, peerPin) {
		_ = WriteControl(conn, FrameHelloAck, HelloAck{Protocol: ProtocolID, OK: false, Reason: "pair_required", Message: "This device has not paired with yours. Pair the devices first."})
		return
	}
	if hello.DeviceID != "" && !equalFold(hello.DeviceID, peerID) {
		_ = WriteControl(conn, FrameHelloAck, HelloAck{Protocol: ProtocolID, OK: false, Reason: "device_mismatch", Message: "The other device claimed an identity that does not match its certificate."})
		return
	}
	if !s.SettingsSnapshot().Enabled {
		_ = WriteControl(conn, FrameHelloAck, HelloAck{Protocol: ProtocolID, OK: false, Reason: "disabled", Message: "File transfer is turned off on this device."})
		return
	}
	s.mu.Lock()
	port := s.port
	name := s.identity.Name
	s.mu.Unlock()
	ack := HelloAck{Protocol: ProtocolID, OK: true, Mode: ModeSend, DeviceID: s.identity.DeviceID, DeviceName: name}
	_ = port
	if err := WriteControl(conn, FrameHelloAck, ack); err != nil {
		return
	}
	frame, err := ReadFrame(conn)
	if err != nil || frame.Type != FrameManifest {
		return
	}
	var manifest Manifest
	if err := DecodeControl(frame, &manifest); err != nil {
		_ = WriteControl(conn, FrameError, Failure{Reason: "manifest_invalid", Message: "The file list could not be read."})
		return
	}
	if reason, message := manifest.Validate(DefaultLimits(), true); reason != "" {
		_ = WriteControl(conn, FrameManifestResult, ManifestResult{Accepted: false, TransferID: manifest.TransferID, Protocol: ProtocolID, Reason: reason, Message: message})
		return
	}
	receiver := NewReceiver(s.cache, &manifest, DefaultLimits(), peerID, trusted.Name)
	if reason, message := receiver.Prepare(); reason != "" {
		_ = WriteControl(conn, FrameManifestResult, ManifestResult{Accepted: false, TransferID: manifest.TransferID, Protocol: ProtocolID, Reason: reason, Message: message})
		s.history.Add(HistoryEntry{ID: manifest.TransferID, Direction: "receive", DeviceID: peerID, DeviceName: trusted.Name, Summary: manifest.DescribeSummary(), Payload: manifest.Payload, State: StateFailed, Reason: reason, Message: message, StartedUnixMs: NowUnixMs()})
		return
	}
	result := ManifestResult{Accepted: true, TransferID: manifest.TransferID, Protocol: ProtocolID, Received: receiver.ResumeInfo()}
	if err := WriteControl(conn, FrameManifestResult, result); err != nil {
		return
	}
	s.trust.Touch(peerID, peerAddress, 0)
	s.setActivity(Activity{ID: manifest.TransferID, Direction: "receive", Delivery: DeliveryClipboard, State: StateTransferring, PeerID: peerID, PeerName: trusted.Name, Summary: manifest.DescribeSummary(), Payload: manifest.Payload, Total: manifest.TotalBytes, EntriesTotal: manifest.TotalFiles, StartedUnixMs: NowUnixMs()})

	for {
		_ = conn.SetReadDeadline(time.Now().Add(2 * time.Minute))
		frame, err := ReadFrame(conn)
		if err != nil {
			receiver.Fail("disconnected", "The other device stopped sending.")
			s.finishActivityAt(manifest.TransferID, StateFailed, "disconnected", "The other device stopped sending.", &manifest, NowUnixMs())
			return
		}
		switch frame.Type {
		case FrameChunkData:
			entry, chunk, data, err := ParseChunkFrame(frame)
			if err != nil {
				_ = WriteControl(conn, FrameError, Failure{Reason: "chunk_invalid", Message: err.Error()})
				receiver.Fail("chunk_invalid", err.Error())
				s.finishActivity(manifest.TransferID, StateFailed, "chunk_invalid", err.Error(), &manifest)
				return
			}
			ok, reason, message := receiver.WriteChunk(entry, chunk, data)
			s.updateActivity(manifest.TransferID, func(activity *Activity) {
				activity.Bytes = receiver.BytesReceived()
				if entry >= 0 && entry < len(manifest.Entries) {
					activity.CurrentEntry = filepath.Base(manifest.Entries[entry].RelativePath)
				}
			})
			if err := WriteControl(conn, FrameChunkResult, ChunkResult{Entry: entry, Chunk: chunk, OK: ok, Reason: reason, Message: message}); err != nil {
				return
			}
			if !ok {
				receiver.Fail(reason, message)
				s.finishActivity(manifest.TransferID, StateFailed, reason, message, &manifest)
				return
			}
		case FrameEntryComplete:
			var request EntryResult
			if err := DecodeControl(frame, &request); err != nil {
				return
			}
			reason, message := receiver.CompleteEntry(request.Entry)
			ok := reason == ""
			s.updateActivity(manifest.TransferID, func(activity *Activity) {
				activity.Bytes = receiver.BytesReceived()
				if request.Entry >= 0 && request.Entry < len(manifest.Entries) {
					activity.CurrentEntry = filepath.Base(manifest.Entries[request.Entry].RelativePath)
				}
			})
			if err := WriteControl(conn, FrameEntryComplete, EntryResult{Entry: request.Entry, OK: ok, Reason: reason, Message: message}); err != nil {
				return
			}
			if !ok {
				receiver.Fail(reason, message)
				s.finishActivity(manifest.TransferID, StateFailed, reason, message, &manifest)
				return
			}
		case FrameCancel:
			receiver.Fail("cancelled", "The other device cancelled the transfer.")
			s.finishActivity(manifest.TransferID, StateCancelled, "cancelled", "The other device cancelled the transfer.", &manifest)
			return
		case FrameTaskState:
			continue
		default:
			_ = WriteControl(conn, FrameError, Failure{Reason: "unsupported_frame", Message: "This device sent an unexpected message."})
			return
		}
		if s.allEntriesComplete(receiver, &manifest) {
			break
		}
	}
	paths, reason, message := receiver.Finish()
	if reason != "" {
		s.finishActivity(manifest.TransferID, StateFailed, reason, message, &manifest)
		_ = WriteControl(conn, FrameTaskState, TaskState{TransferID: manifest.TransferID, State: StateFailed, Reason: reason, Message: message})
		return
	}
	_ = WriteControl(conn, FrameTaskState, TaskState{TransferID: manifest.TransferID, State: StateCompleted, BytesReceived: receiver.CompletedBytes()})
	s.finishActivity(manifest.TransferID, StateCompleted, "", manifest.DescribeSummary(), &manifest)
	s.updateActivity(manifest.TransferID, func(activity *Activity) { activity.Paths = paths })

	settings := s.SettingsSnapshot()
	if !settings.AutoReceive {
		return
	}
	event := ReceivedEvent{TransferID: manifest.TransferID, Payload: manifest.Payload, Paths: paths, DeviceID: peerID, DeviceName: trusted.Name, Summary: manifest.DescribeSummary()}
	if manifest.IsTextPayload() && len(paths) > 0 {
		if data, err := os.ReadFile(paths[0]); err == nil && int64(len(data)) <= 1024*1024 && utf8.Valid(data) {
			event.Text = string(data)
		}
	}
	s.mu.Lock()
	handler := s.onReceived
	s.mu.Unlock()
	if handler == nil {
		return
	}
	ready := handler(event)
	for _, path := range paths {
		if manifest.IsTextPayload() {
			_ = os.Remove(path)
			break
		}
	}
	s.SetClipboardReady(manifest.TransferID, ready)
	if ready {
		_ = WriteControl(conn, FrameTaskState, TaskState{TransferID: manifest.TransferID, State: StateClipboardReady, BytesReceived: receiver.CompletedBytes()})
	}
	s.notifyChanged()
}

func (s *Service) allEntriesComplete(receiver *Receiver, manifest *Manifest) bool {
	for index := range manifest.Entries {
		entry := &manifest.Entries[index]
		if entry.IsDirectory() {
			continue
		}
		if !receiver.Record.IsCompleted(index) {
			return false
		}
	}
	return true
}

func defaultIfEmpty(value, fallback string) string {
	if strings.TrimSpace(value) == "" {
		return fallback
	}
	return value
}
