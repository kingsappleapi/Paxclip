package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/OnjLouis/Clipman/ClipmanLinuxBackend/internal/filetransfer"
)

// ftSettings is the subset of preferences the file-transfer engine needs.
type ftSettings struct {
	Enabled        bool   `json:"enabled"`
	DeviceName     string `json:"device_name"`
	AutoReceive    bool   `json:"auto_receive"`
	AutoSendFiles  bool   `json:"auto_send_files"`
	SyncText       bool   `json:"sync_text"`
	CacheMaxBytes  int64  `json:"cache_max_bytes"`
	RetentionHours int    `json:"retention_hours"`
	// AllowUnpairedOffers admits file offers from devices that are not paired (ADR-012). Off by
	// default: the desktop clients ship it off too.
	AllowUnpairedOffers bool `json:"allow_unpaired_offers"`
	// UnpairedHintShown records the one-time explanation shown when the switch is first turned on.
	UnpairedHintShown bool `json:"unpaired_hint_shown"`
}

func defaultFTSettings() ftSettings {
	return ftSettings{
		Enabled:        true,
		AutoReceive:    true,
		AutoSendFiles:  true,
		SyncText:       true,
		CacheMaxBytes:  2 * 1024 * 1024 * 1024,
		RetentionHours: 24,
	}
}

// fileTransferBridge connects the JSON-line RPC surface to the transfer service and turns its
// callbacks into events the GTK application handles on the main loop.
type fileTransferBridge struct {
	mu           sync.Mutex
	service      *filetransfer.Service
	settings     ftSettings
	directory    string
	settingsPath string
	emit         func(map[string]any)
	pendingPairs map[string]chan bool
	pendingPub   map[string]chan bool
	pendingOffers map[string]chan *filetransfer.OfferDecision
	devicesTimer *time.Timer
	closed       bool
}

func newFileTransferBridge(directory, settingsPath string, emit func(map[string]any)) *fileTransferBridge {
	bridge := &fileTransferBridge{
		settings:      defaultFTSettings(),
		directory:     directory,
		settingsPath:  settingsPath,
		emit:          emit,
		pendingPairs:  map[string]chan bool{},
		pendingPub:    map[string]chan bool{},
		pendingOffers: map[string]chan *filetransfer.OfferDecision{},
	}
	if data, err := os.ReadFile(settingsPath); err == nil {
		var stored ftSettings
		if json.Unmarshal(data, &stored) == nil {
			bridge.settings = mergeFTSettings(stored)
		}
	}
	return bridge
}

func mergeFTSettings(stored ftSettings) ftSettings {
	merged := defaultFTSettings()
	merged.Enabled = stored.Enabled
	merged.AutoReceive = stored.AutoReceive
	merged.AutoSendFiles = stored.AutoSendFiles
	merged.SyncText = stored.SyncText
	merged.AllowUnpairedOffers = stored.AllowUnpairedOffers
	merged.UnpairedHintShown = stored.UnpairedHintShown
	if strings.TrimSpace(stored.DeviceName) != "" {
		merged.DeviceName = strings.TrimSpace(stored.DeviceName)
	}
	if stored.CacheMaxBytes > 0 {
		merged.CacheMaxBytes = stored.CacheMaxBytes
	}
	if stored.RetentionHours > 0 {
		merged.RetentionHours = stored.RetentionHours
	}
	return merged
}

func (b *fileTransferBridge) saveSettings() {
	data, err := json.MarshalIndent(b.settings, "", "  ")
	if err != nil {
		return
	}
	if err := os.MkdirAll(filepath.Dir(b.settingsPath), 0700); err != nil {
		return
	}
	_ = os.WriteFile(b.settingsPath, data, 0600)
}

func (b *fileTransferBridge) engineSettings() filetransfer.Settings {
	return filetransfer.Settings{
		Enabled:             b.settings.Enabled,
		DeviceName:          b.settings.DeviceName,
		AutoReceive:         b.settings.AutoReceive,
		SyncText:            b.settings.SyncText,
		CacheMaxBytes:       b.settings.CacheMaxBytes,
		RetentionHours:      b.settings.RetentionHours,
		MaxConcurrent:       2,
		AllowUnpairedOffers: b.settings.AllowUnpairedOffers,
		UnpairedHintShown:   b.settings.UnpairedHintShown,
	}
}

// ensureService starts the engine once, registering every callback.
func (b *fileTransferBridge) ensureService() error {
	b.mu.Lock()
	if b.service != nil || b.closed {
		b.mu.Unlock()
		return nil
	}
	settings := b.engineSettings()
	b.mu.Unlock()
	service, err := filetransfer.NewService(b.directory, settings)
	if err != nil {
		return err
	}
	service.OnActivity(func(activity filetransfer.Activity) {
		b.emitEvent(map[string]any{"kind": "activity", "activity": activity})
	})
	service.OnChanged(func() { b.scheduleDevicesEvent() })
	service.OnLog(func(message string) { fmt.Fprintln(os.Stderr, "file-transfer:", message) })
	service.OnReceived(func(event filetransfer.ReceivedEvent) bool {
		id := event.TransferID
		channel := make(chan bool, 1)
		b.mu.Lock()
		b.pendingPub[id] = channel
		b.mu.Unlock()
		b.emitEvent(map[string]any{"kind": "publish", "publish": event})
		select {
		case approved := <-channel:
			return approved
		case <-time.After(25 * time.Second):
			b.mu.Lock()
			delete(b.pendingPub, id)
			b.mu.Unlock()
			return false
		}
	})
	service.OnPairRequest(func(request filetransfer.PairRequest) bool {
		id := filetransfer.NewTransferID()
		channel := make(chan bool, 1)
		b.mu.Lock()
		b.pendingPairs[id] = channel
		b.mu.Unlock()
		b.emitEvent(map[string]any{"kind": "pair_request", "id": id, "request": request})
		select {
		case approved := <-channel:
			return approved
		case <-time.After(60 * time.Second):
			b.mu.Lock()
			delete(b.pendingPairs, id)
			b.mu.Unlock()
			return false
		}
	})
	service.OnOffer(func(request filetransfer.OfferRequest) *filetransfer.OfferDecision {
		// The GUI answers with filetransfer_offer_decision. A missing answer inside the offer TTL is
		// a refusal, never an acceptance (ADR-009).
		channel := make(chan *filetransfer.OfferDecision, 1)
		b.mu.Lock()
		b.pendingOffers[request.ID] = channel
		b.mu.Unlock()
		b.emitEvent(map[string]any{"kind": "offer_request", "id": request.ID, "request": request})
		wait := time.Duration(filetransfer.OfferRequestTimeoutMilliseconds) * time.Millisecond
		select {
		case decision := <-channel:
			return decision
		case <-time.After(wait):
			b.mu.Lock()
			delete(b.pendingOffers, request.ID)
			b.mu.Unlock()
			return nil
		}
	})
	b.mu.Lock()
	if b.service != nil { // configured concurrently
		b.mu.Unlock()
		service.Stop()
		return nil
	}
	b.service = service
	b.mu.Unlock()
	b.scheduleDevicesEvent()
	return nil
}

func (b *fileTransferBridge) emitEvent(value map[string]any) {
	if b.emit == nil {
		return
	}
	value["event"] = "filetransfer"
	b.emit(value)
}

func (b *fileTransferBridge) scheduleDevicesEvent() {
	b.mu.Lock()
	if b.devicesTimer != nil {
		b.devicesTimer.Stop()
	}
	b.devicesTimer = time.AfterFunc(300*time.Millisecond, func() {
		b.mu.Lock()
		service := b.service
		b.mu.Unlock()
		if service == nil {
			return
		}
		b.emitEvent(map[string]any{"kind": "devices", "devices": service.Devices(), "status": service.Status()})
	})
	b.mu.Unlock()
}

func (b *fileTransferBridge) close() {
	b.mu.Lock()
	b.closed = true
	service := b.service
	b.service = nil
	b.mu.Unlock()
	if service != nil {
		service.Stop()
	}
}

// handle answers one filetransfer_* action. The caller writes the response.
func (b *fileTransferBridge) handle(action string, raw json.RawMessage) (any, error) {
	switch action {
	case "filetransfer_configure":
		var params ftSettings
		if err := json.Unmarshal(raw, &params); err != nil {
			return nil, err
		}
		b.mu.Lock()
		b.settings = mergeFTSettings(params)
		if b.settings.DeviceName == "" {
			if host, err := os.Hostname(); err == nil {
				b.settings.DeviceName = host
			}
		}
		settings := b.settings
		b.saveSettings()
		b.mu.Unlock()
		if err := b.ensureService(); err != nil {
			return nil, err
		}
		b.mu.Lock()
		service := b.service
		b.mu.Unlock()
		if err := service.ApplySettings(b.engineSettings()); err != nil {
			return nil, err
		}
		return map[string]any{"settings": settings, "status": service.Status()}, nil
	case "filetransfer_status":
		if err := b.ensureService(); err != nil {
			return nil, err
		}
		b.mu.Lock()
		service := b.service
		settings := b.settings
		b.mu.Unlock()
		return map[string]any{"settings": settings, "status": service.Status(), "devices": service.Devices()}, nil
	case "filetransfer_devices":
		if err := b.ensureService(); err != nil {
			return nil, err
		}
		b.mu.Lock()
		service := b.service
		b.mu.Unlock()
		service.Probe()
		return map[string]any{"devices": service.Devices(), "status": service.Status()}, nil
	case "filetransfer_begin_pairing":
		if err := b.ensureService(); err != nil {
			return nil, err
		}
		b.mu.Lock()
		service := b.service
		b.mu.Unlock()
		code, expires, err := service.BeginPairing()
		if err != nil {
			return nil, err
		}
		return map[string]any{"code": code, "expires_unix_ms": expires}, nil
	case "filetransfer_end_pairing":
		b.mu.Lock()
		service := b.service
		b.mu.Unlock()
		if service != nil {
			service.EndPairing()
		}
		return map[string]any{"ok": true}, nil
	case "filetransfer_pair":
		var params struct {
			Address string `json:"address"`
			Port    int    `json:"port"`
			Code    string `json:"code"`
		}
		if err := json.Unmarshal(raw, &params); err != nil {
			return nil, err
		}
		if err := b.ensureService(); err != nil {
			return nil, err
		}
		b.mu.Lock()
		service := b.service
		b.mu.Unlock()
		result := service.PairWithAddress(strings.TrimSpace(params.Address), params.Port, params.Code)
		return pairingResultMap(result), nil
	case "filetransfer_pair_request":
		var params struct {
			DeviceID string `json:"device_id"`
		}
		if err := json.Unmarshal(raw, &params); err != nil {
			return nil, err
		}
		if err := b.ensureService(); err != nil {
			return nil, err
		}
		b.mu.Lock()
		service := b.service
		b.mu.Unlock()
		return pairingResultMap(service.RequestPair(params.DeviceID)), nil
	case "filetransfer_pair_decision":
		var params struct {
			ID      string `json:"id"`
			Approve bool   `json:"approve"`
		}
		if err := json.Unmarshal(raw, &params); err != nil {
			return nil, err
		}
		b.mu.Lock()
		channel := b.pendingPairs[params.ID]
		delete(b.pendingPairs, params.ID)
		b.mu.Unlock()
		if channel != nil {
			channel <- params.Approve
		}
		return map[string]any{"ok": true}, nil
	case "filetransfer_forget":
		var params struct {
			DeviceID string `json:"device_id"`
		}
		if err := json.Unmarshal(raw, &params); err != nil {
			return nil, err
		}
		b.mu.Lock()
		service := b.service
		b.mu.Unlock()
		if service == nil {
			return map[string]any{"ok": true}, nil
		}
		if err := service.Forget(params.DeviceID); err != nil {
			return nil, err
		}
		return map[string]any{"ok": true, "devices": service.Devices()}, nil
	case "filetransfer_prefer":
		var params struct {
			DeviceID string `json:"device_id"`
		}
		if err := json.Unmarshal(raw, &params); err != nil {
			return nil, err
		}
		b.mu.Lock()
		service := b.service
		b.mu.Unlock()
		if service == nil {
			return nil, fmt.Errorf("file transfer is not configured")
		}
		if err := service.Prefer(params.DeviceID); err != nil {
			return nil, err
		}
		return map[string]any{"ok": true, "devices": service.Devices()}, nil
	case "filetransfer_send":
		var params struct {
			Paths []string `json:"paths"`
		}
		if err := json.Unmarshal(raw, &params); err != nil {
			return nil, err
		}
		if err := b.ensureService(); err != nil {
			return nil, err
		}
		b.mu.Lock()
		service := b.service
		b.mu.Unlock()
		id, err := service.QueueFiles(params.Paths)
		if err != nil {
			return nil, err
		}
		return map[string]any{"activity_id": id}, nil
	case "filetransfer_send_text":
		var params struct {
			Text string `json:"text"`
		}
		if err := json.Unmarshal(raw, &params); err != nil {
			return nil, err
		}
		if err := b.ensureService(); err != nil {
			return nil, err
		}
		b.mu.Lock()
		service := b.service
		b.mu.Unlock()
		id, err := service.QueueText(params.Text)
		if err != nil {
			return nil, err
		}
		return map[string]any{"activity_id": id}, nil
	case "filetransfer_auto_copy":
		var params struct {
			Paths     []string `json:"paths"`
			Operation string   `json:"operation"`
		}
		if err := json.Unmarshal(raw, &params); err != nil {
			return nil, err
		}
		b.mu.Lock()
		settings := b.settings
		b.mu.Unlock()
		if !settings.Enabled || !settings.AutoSendFiles || len(params.Paths) == 0 || strings.EqualFold(params.Operation, "move") {
			return map[string]any{"queued": false}, nil
		}
		if err := b.ensureService(); err != nil {
			return nil, err
		}
		b.mu.Lock()
		service := b.service
		b.mu.Unlock()
		id, err := service.QueueFiles(params.Paths)
		if err != nil {
			return map[string]any{"queued": false, "reason": err.Error()}, nil
		}
		return map[string]any{"queued": true, "activity_id": id}, nil
	case "filetransfer_auto_text":
		var params struct {
			Text string `json:"text"`
		}
		if err := json.Unmarshal(raw, &params); err != nil {
			return nil, err
		}
		b.mu.Lock()
		settings := b.settings
		b.mu.Unlock()
		if !settings.Enabled || !settings.SyncText || strings.TrimSpace(params.Text) == "" {
			return map[string]any{"queued": false}, nil
		}
		if err := b.ensureService(); err != nil {
			return nil, err
		}
		b.mu.Lock()
		service := b.service
		b.mu.Unlock()
		id, err := service.QueueText(params.Text)
		if err != nil {
			return map[string]any{"queued": false, "reason": err.Error()}, nil
		}
		return map[string]any{"queued": true, "activity_id": id}, nil
	case "filetransfer_send_direct":
		var params struct {
			Paths    []string `json:"paths"`
			DeviceID string   `json:"device_id"`
		}
		if err := json.Unmarshal(raw, &params); err != nil {
			return nil, err
		}
		if err := b.ensureService(); err != nil {
			return nil, err
		}
		b.mu.Lock()
		service := b.service
		b.mu.Unlock()
		id, err := service.QueueDirectSend(params.Paths, params.DeviceID)
		if err != nil {
			return nil, err
		}
		return map[string]any{"activity_id": id}, nil
	case "filetransfer_offer_decision":
		var params struct {
			ID          string `json:"id"`
			Accept      bool   `json:"accept"`
			OpenFolder  bool   `json:"open_folder"`
			Destination string `json:"destination"`
			Reason      string `json:"reason"`
			Message     string `json:"message"`
		}
		if err := json.Unmarshal(raw, &params); err != nil {
			return nil, err
		}
		b.mu.Lock()
		channel := b.pendingOffers[params.ID]
		delete(b.pendingOffers, params.ID)
		b.mu.Unlock()
		if channel != nil {
			channel <- &filetransfer.OfferDecision{
				Accepted:             params.Accept,
				OpenFolder:           params.OpenFolder,
				DestinationDirectory: params.Destination,
				Reason:               params.Reason,
				Message:              params.Message,
			}
		}
		return map[string]any{"ok": channel != nil}, nil
	case "filetransfer_pending_parts":
		b.mu.Lock()
		service := b.service
		b.mu.Unlock()
		if service == nil {
			return map[string]any{"pending": []any{}}, nil
		}
		return map[string]any{"pending": service.PendingParts()}, nil
	case "filetransfer_clear_pending":
		b.mu.Lock()
		service := b.service
		b.mu.Unlock()
		if service == nil {
			return map[string]any{"removed": 0}, nil
		}
		return map[string]any{"removed": service.ClearPendingParts()}, nil
	case "filetransfer_activities":
		b.mu.Lock()
		service := b.service
		b.mu.Unlock()
		if service == nil {
			return map[string]any{"activities": []any{}}, nil
		}
		return map[string]any{"activities": service.Activities()}, nil
	case "filetransfer_cancel":
		var params struct {
			ID string `json:"id"`
		}
		if err := json.Unmarshal(raw, &params); err != nil {
			return nil, err
		}
		b.mu.Lock()
		service := b.service
		b.mu.Unlock()
		if service == nil {
			return map[string]any{"cancelled": false}, nil
		}
		return map[string]any{"cancelled": service.Cancel(params.ID)}, nil
	case "filetransfer_clipboard_ready":
		var params struct {
			TransferID string `json:"transfer_id"`
			OK         bool   `json:"ok"`
		}
		if err := json.Unmarshal(raw, &params); err != nil {
			return nil, err
		}
		b.mu.Lock()
		channel := b.pendingPub[params.TransferID]
		delete(b.pendingPub, params.TransferID)
		service := b.service
		b.mu.Unlock()
		if channel != nil {
			channel <- params.OK
		}
		if service != nil {
			service.SetClipboardReady(params.TransferID, params.OK)
		}
		return map[string]any{"ok": true}, nil
	case "filetransfer_history":
		b.mu.Lock()
		service := b.service
		b.mu.Unlock()
		if service == nil {
			return map[string]any{"history": []any{}}, nil
		}
		return map[string]any{"history": service.History()}, nil
	case "filetransfer_clear_history":
		b.mu.Lock()
		service := b.service
		b.mu.Unlock()
		if service != nil {
			service.ClearHistory()
		}
		return map[string]any{"ok": true}, nil
	case "filetransfer_clear_cache":
		b.mu.Lock()
		service := b.service
		b.mu.Unlock()
		if service == nil {
			return map[string]any{"ok": true}, nil
		}
		if err := service.ClearCache(); err != nil {
			return nil, err
		}
		return map[string]any{"ok": true, "status": service.Status()}, nil
	}
	return nil, fmt.Errorf("unknown file transfer action %s", action)
}

func pairingResultMap(result filetransfer.PairingResult) map[string]any {
	return map[string]any{
		"ok":               result.Succeeded,
		"already_paired":   result.AlreadyPaired,
		"reason":           result.Reason,
		"message":          result.Message,
		"device_id":        result.DeviceID,
		"device_name":      result.DeviceName,
		"certificate_pin":  result.CertificatePin,
	}
}

// isFileTransferAction keeps the main loop's routing readable.
func isFileTransferAction(action string) bool {
	return strings.HasPrefix(action, "filetransfer_")
}
