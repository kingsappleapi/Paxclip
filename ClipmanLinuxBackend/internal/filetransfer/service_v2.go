package filetransfer

import (
	"context"
	"crypto/tls"
	"errors"
	"time"
)

// OfferRequest is what the graphical application shows when a device offers files. It is a summary,
// never the entry table: the table arrives only after the person pressed Save (ADR-002).
type OfferRequest struct {
	ID              string             `json:"id"`
	TransferID      string             `json:"transfer_id"`
	DeviceID        string             `json:"device_id"`
	DeviceName      string             `json:"device_name"`
	Address         string             `json:"address"`
	Paired          bool               `json:"paired"`
	RootName        string             `json:"root_name"`
	Layout          string             `json:"layout"`
	TopLevel        []string           `json:"top_level"`
	EntriesEstimate *int64             `json:"entries_estimate,omitempty"`
	BytesEstimate   *int64             `json:"bytes_estimate,omitempty"`
	ChunkSize       int                `json:"chunk_size"`
	ExpiresUnixMs   int64              `json:"expires_unix_ms"`
	Previous        *PendingPartRecord `json:"previous,omitempty"`
}

// OnOffer registers the save prompt. It may block while the person decides; returning nil means the
// offer timed out.
func (s *Service) OnOffer(callback func(OfferRequest) *OfferDecision) {
	s.mu.Lock()
	s.onOffer = callback
	s.mu.Unlock()
}

// PendingParts lists interrupted direct sends that still have bytes on disk.
func (s *Service) PendingParts() []PendingPartRecord {
	return s.pending.Records()
}

// ClearPendingParts deletes every recorded part file and returns how many were removed.
func (s *Service) ClearPendingParts() int {
	removed := s.pending.RemoveAll()
	s.notifyChanged()
	return removed
}

// QueueDirectSend offers a selection to one device (or the preferred one when deviceID is empty).
// The quote is built on the worker so the UI stays responsive for a huge folder.
func (s *Service) QueueDirectSend(paths []string, deviceID string) (string, error) {
	if !s.SettingsSnapshot().Enabled {
		return "", errors.New("file_transfer_disabled")
	}
	if len(paths) == 0 {
		return "", errors.New("empty_selection")
	}
	target, err := s.deviceFor(deviceID)
	if err != nil {
		return "", err
	}
	id := NewTransferID()
	s.setActivity(Activity{
		ID:            id,
		Direction:     "send",
		Delivery:      DeliveryDirect,
		State:         StateCreated,
		PeerID:        target.DeviceID,
		PeerName:      target.Name,
		Payload:       PayloadFiles,
		Summary:       "Preparing the file list…",
		StartedUnixMs: NowUnixMs(),
	})
	cancel := make(chan struct{})
	s.mu.Lock()
	s.cancels[id] = cancel
	s.mu.Unlock()
	pathsCopy := append([]string(nil), paths...)
	s.wg.Add(1)
	go func() {
		defer s.wg.Done()
		s.runDirectSend(id, target, pathsCopy, cancel)
	}()
	return id, nil
}

// deviceFor resolves a send target and refreshes its address from discovery when it is nearby.
func (s *Service) deviceFor(deviceID string) (PairedDevice, error) {
	if deviceID == "" {
		return s.preferredDevice()
	}
	s.mu.Lock()
	devices := s.trust.Snapshot()
	var discovered []DiscoveredPeer
	if s.discovery != nil {
		discovered = s.discovery.Peers()
	}
	s.mu.Unlock()
	var chosen *PairedDevice
	for index := range devices {
		if equalFold(devices[index].DeviceID, deviceID) {
			copy := devices[index]
			chosen = &copy
			break
		}
	}
	if chosen == nil {
		return PairedDevice{}, errors.New("no_paired_device")
	}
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
	return *chosen, nil
}

func (s *Service) runDirectSend(id string, target PairedDevice, paths []string, cancel chan struct{}) {
	s.concurrent <- struct{}{}
	defer func() { <-s.concurrent }()

	s.updateActivity(id, func(activity *Activity) {
		activity.State = StateOffered
		activity.Summary = "Reading the selection…"
	})
	plan, reason, message := PlanDirectSend(paths, V2Limits(), DefaultChunkSize, NowUnixMs())
	if reason != "" {
		s.finishActivity(id, StateFailed, reason, message, nil)
		return
	}
	defer plan.Close()
	// The activity id is the transfer id the other side sees, so both logs name the same transfer.
	plan.Offer.TransferID = id
	s.updateActivity(id, func(activity *Activity) {
		activity.Summary = plan.Offer.RootName + " · " + itoa(plan.Count()) + " item(s)"
		activity.Total = plan.TotalBytes()
		activity.EntriesTotal = plan.Count()
	})

	result := SendDirectOffer(context.Background(), s.identity, target, plan, cancel, func(progress DirectSendProgress) {
		s.updateActivity(id, func(activity *Activity) {
			activity.State = StateTransferring
			activity.Bytes = progress.Bytes
			activity.CurrentEntry = progress.Current
			activity.BytesPerSecond = progress.BytesPerSecond
			activity.EntriesDone = progress.EntriesDone
		})
	})
	if result.Succeeded {
		s.updateActivity(id, func(activity *Activity) {
			activity.Bytes = result.Bytes
			activity.Total = plan.TotalBytes()
			activity.EntriesDone = plan.Count()
			activity.CurrentEntry = ""
		})
		s.finishActivity(id, StateCompleted, "", result.Message, nil)
		return
	}
	state := StateFailed
	switch {
	case result.Declined:
		state = StateDeclined
	case result.Cancelled:
		state = StateCancelled
	}
	s.finishActivityAt(id, state, result.Reason, result.Message, nil, NowUnixMs())
}

// handleOffer serves a file-transfer/2 connection: greeting, offer prompt, then the streamed
// manifest and chunks. Nothing on disk is touched before the prompt was answered with Save.
func (s *Service) handleOffer(conn *tls.Conn, hello Hello, peerPin, peerID, peerAddress string) {
	s.mu.Lock()
	settings := s.settings
	identity := s.identity
	approver := s.onOffer
	s.mu.Unlock()

	refuseHello := func(reason, message string) {
		_ = WriteControl(conn, FrameHelloAck, HelloAck{
			Protocol:     ProtocolIDV2,
			Mode:         ModeTransfer,
			OK:           false,
			Reason:       reason,
			Message:      message,
			DeviceID:     identity.DeviceID,
			DeviceName:   identity.Name,
			Capabilities: Capabilities(),
		})
	}
	if !settings.Enabled {
		refuseHello("disabled", "File transfer is turned off on this device.")
		return
	}
	trusted, paired := s.trust.Find(peerID)
	if paired && !equalFold(trusted.CertificatePin, peerPin) {
		refuseHello("pair_required", "This device has not paired with yours. Pair the devices first.")
		return
	}
	if !paired && !settings.AllowUnpairedOffers && !s.grants.IsGranted(peerPin, NowUnixMs()) {
		// ADR-007: an unpaired device needs the person to have allowed it, once per session.
		refuseHello("pair_required", "This device only accepts files from paired devices.")
		return
	}
	if approver == nil {
		refuseHello("receive_unsupported", "This device cannot show the save prompt right now.")
		return
	}

	// The accepted greeting is sent by ReceiveDirectOffer itself; writing it here as well would put
	// two HELLO_ACK frames on the wire and the sender would read the second one as its answer.
	peer := OfferPeer{
		CertificatePin: peerPin,
		DeviceID:       peerID,
		DeviceName:     defaultIfEmpty(hello.DeviceName, "Paxclip device"),
		Address:        peerAddress,
		Paired:         paired,
	}
	if paired {
		peer.DeviceName = defaultIfEmpty(trusted.Name, peer.DeviceName)
	}

	transferID := ""
	queueHeld := false
	var decisionReason, decisionMessage string

	result := ReceiveDirectOffer(conn, hello, identity, func(offer Offer, _ OfferPeer, previous *PendingPartRecord) *OfferDecision {
		transferID = offer.TransferID
		if held, reason, message := s.offers.TryBegin(peerID, NowUnixMs()); !held {
			decisionReason, decisionMessage = reason, message
			return &OfferDecision{Accepted: false, Reason: reason, Message: message}
		}
		queueHeld = true

		request := OfferRequest{
			ID:              NewTransferID(),
			TransferID:      offer.TransferID,
			DeviceID:        peerID,
			DeviceName:      peer.DeviceName,
			Address:         peerAddress,
			Paired:          paired,
			RootName:        offer.RootName,
			Layout:          offer.Layout,
			TopLevel:        append([]string(nil), offer.TopLevel...),
			EntriesEstimate: offer.EntriesEstimate,
			BytesEstimate:   offer.BytesEstimate,
			ChunkSize:       offer.ChunkSize,
			ExpiresUnixMs:   offer.ExpiresUnixMs,
			Previous:        previous,
		}
		summary := offer.RootName
		if offer.EntriesEstimate != nil {
			summary += " · " + itoa(int(*offer.EntriesEstimate)) + " item(s)"
		}
		s.setActivity(Activity{
			ID:            offer.TransferID,
			Direction:     "receive",
			Delivery:      DeliveryDirect,
			State:         StateOffered,
			PeerID:        peerID,
			PeerName:      peer.DeviceName,
			Summary:       summary,
			Payload:       PayloadFiles,
			EntriesTotal:  intValue(offer.EntriesEstimate),
			Total:         int64Value(offer.BytesEstimate),
			StartedUnixMs: NowUnixMs(),
		})

		s.log("offer from " + peer.DeviceName + " (" + offer.RootName + ")")
		answer := approver(request)
		if answer == nil {
			decisionReason, decisionMessage = "offer_timeout", "Nobody answered this offer in time."
			return &OfferDecision{Accepted: false, Reason: "offer_timeout", Message: "Nobody answered this offer in time."}
		}
		if answer.Accepted {
			return answer
		}
		decisionReason = defaultString(answer.Reason, "user_declined")
		decisionMessage = defaultString(answer.Message, "The other person declined this transfer.")
		return answer
	}, s.pending, V2Limits(), peer, func(progress DirectSendProgress) {
		s.updateActivity(transferID, func(activity *Activity) {
			activity.State = StateTransferring
			activity.Bytes = progress.Bytes
			if progress.Total > 0 {
				activity.Total = progress.Total
			}
			activity.CurrentEntry = progress.Current
			activity.EntriesDone = progress.EntriesDone
		})
	})
	if queueHeld {
		s.offers.End()
	}

	if transferID == "" {
		transferID = hello.TransferID
	}
	now := NowUnixMs()
	// The activity is created only once the prompt opens, so a refusal before that leaves no task.
	if s.activityExists(transferID) {
		if result.Succeeded {
			s.updateActivity(transferID, func(activity *Activity) {
				activity.Paths = []string{result.DestinationPath}
				activity.Bytes = result.Bytes
				activity.EntriesDone = result.Entries
				activity.EntriesTotal = result.Entries
				activity.CurrentEntry = ""
			})
			s.finishActivityAt(transferID, StateCompleted, "", result.Summary, nil, now)
			if !paired {
				// ADR-007: the session grant lives in memory and expires on its own.
				s.grants.Grant(peerPin, now, OfferTTLMilliseconds)
			}
		} else {
			state := StateFailed
			reason := defaultString(result.Reason, decisionReason)
			message := defaultString(result.Message, decisionMessage)
			switch {
			case result.Declined:
				state = StateDeclined
			case result.Cancelled:
				state = StateCancelled
			case reason == "offer_expired":
				state = StateExpired
			}
			s.finishActivityAt(transferID, state, reason, message, nil, now)
		}
	}

	// Interrupted transfers leave part files behind; record them so a later offer can resume and the
	// retention sweep can clean up (ADR-006/010).
	if !result.Succeeded && len(result.PendingParts) > 0 {
		s.pending.Add(transferID, result.DestinationPath, result.PendingParts, now)
	}
	if result.Succeeded {
		s.pending.Remove(transferID)
	}
	s.pending.Sweep(int64(settings.RetentionHours)*int64(time.Hour/time.Millisecond), now)
	if paired {
		s.trust.Touch(peerID, peerAddress, 0)
	}
	s.notifyChanged()
}

func (s *Service) activityExists(id string) bool {
	if id == "" {
		return false
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	_, ok := s.activities[id]
	return ok
}

func intValue(value *int64) int {
	if value == nil {
		return 0
	}
	return int(*value)
}

func int64Value(value *int64) int64 {
	if value == nil {
		return 0
	}
	return *value
}
