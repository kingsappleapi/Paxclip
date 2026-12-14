package filetransfer

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"time"
)

// DirectSendProgress is one tick of a direct send or receive.
type DirectSendProgress struct {
	Bytes          int64
	Total          int64
	EntriesDone    int
	EntriesTotal   int
	Current        string
	BytesPerSecond int64
}

// DirectSendResult reports how an offer ended on the sending side.
type DirectSendResult struct {
	State      string
	Succeeded  bool
	Cancelled  bool
	Declined   bool
	Reason     string
	Message    string
	PeerID     string
	PeerName   string
	Bytes      int64
	Entries    int
	TotalBytes int64
	Summary    string
}

// SendDirectOffer runs the sending half of a direct send: quote first, and move no file bytes until
// the other person pressed Save (ADR-002). OFFER_RESULT{accepted:true} is that gate.
func SendDirectOffer(ctx context.Context, identity *Identity, peer PairedDevice, plan *StreamPlan, cancelled <-chan struct{}, progress func(DirectSendProgress)) DirectSendResult {
	result := DirectSendResult{State: StateCreated, PeerID: peer.DeviceID, PeerName: peer.Name}
	if identity == nil || plan == nil || plan.Offer == nil {
		result.State = StateFailed
		result.Reason = "peer_unavailable"
		result.Message = "There was nothing to offer."
		return result
	}
	if peer.Address == "" || peer.Port <= 0 {
		result.State = StateFailed
		result.Reason = "device_unreachable"
		result.Message = "Paxclip has not seen this device since it was paired."
		return result
	}
	offer := plan.Offer
	result.TotalBytes = plan.TotalBytes()
	result.Entries = plan.Count()
	result.Summary = offer.RootName + " · " + itoa(plan.FileCount()) + " file(s)"

	conn, _, err := DialTLS(ctx, peer.Address, peer.Port, identity, peer.CertificatePin)
	if err != nil {
		result.State = StateFailed
		result.Reason = "connection_failed"
		result.Message = "Paxclip could not reach the other device. Check that it is on and on the same network."
		return result
	}
	defer conn.Close()
	SetDeadline(conn, 60*time.Second)

	done := make(chan struct{})
	if cancelled != nil {
		go func() {
			select {
			case <-cancelled:
				_ = conn.Close()
			case <-done:
			}
		}()
	}
	defer close(done)

	fail := func(reason, message string) DirectSendResult {
		result.State = StateFailed
		result.Reason = reason
		result.Message = message
		return result
	}
	isCancelled := func() bool {
		if cancelled == nil {
			return false
		}
		select {
		case <-cancelled:
			return true
		default:
			return false
		}
	}

	hello := Hello{
		Protocol:   ProtocolIDV2,
		Mode:       ModeOffer,
		DeviceID:   identity.DeviceID,
		DeviceName: identity.Name,
		TransferID: offer.TransferID,
	}
	if err := WriteControl(conn, FrameHello, hello); err != nil {
		return fail(directFailure(err, cancelled))
	}
	var ack HelloAck
	if err := ReadControl(conn, FrameHelloAck, &ack); err != nil {
		return fail(directFailure(err, cancelled))
	}
	if !ack.OK {
		result.State = StateFailed
		result.Reason = defaultString(ack.Reason, "hello_rejected")
		result.Message = defaultString(ack.Message, "The other device refused the connection.")
		return result
	}
	if !HasCapability(ack.Capabilities, CapabilityOffer) {
		result.State = StateFailed
		result.Reason = "direct_send_unsupported"
		result.Message = "The other device cannot receive a direct send. Update Paxclip there first."
		return result
	}
	// ADR-011: the greeting may not claim an identity its certificate does not back.
	expectedID := peer.DeviceID
	if peer.CertificatePin != "" {
		expectedID = DeviceIDFor(peer.CertificatePin)
	}
	if expectedID != "" && ack.DeviceID != "" && !equalFold(ack.DeviceID, expectedID) {
		return fail("device_id_mismatch", "The device that answered is not the device that owns that certificate.")
	}
	if ack.DeviceName != "" {
		result.PeerName = ack.DeviceName
	}

	result.State = StateOffered
	if err := WriteControl(conn, FrameOffer, offer); err != nil {
		return fail(directFailure(err, cancelled))
	}

	frame, err := readFrameSkippingPing(conn)
	if err != nil {
		return fail(directFailure(err, cancelled))
	}
	if frame.Type != FrameOfferResult {
		return fail("protocol_error", "The other device answered with an unexpected message.")
	}
	var decision OfferResult
	if err := DecodeControl(frame, &decision); err != nil {
		return fail("protocol_error", "The other device answered with an unreadable message.")
	}
	if !decision.Accepted {
		reason := defaultString(decision.Reason, "declined")
		message := defaultString(decision.Message, "The other device could not accept this transfer.")
		if reason == "user_declined" {
			result.State = StateDeclined
			result.Declined = true
		} else {
			result.State = StateFailed
		}
		result.Reason = reason
		result.Message = message
		return result
	}

	result.State = StateAccepted
	reader, err := plan.Windows()
	if err != nil {
		return fail("cache_unavailable", "Paxclip could not read back the file list.")
	}
	defer reader.Close()

	started := time.Now()
	var sent int64
	var peak int64
	lastTick := started
	lastBytes := int64(0)
	entriesDone := 0
	report := func(current string) {
		if progress == nil {
			return
		}
		now := time.Now()
		rate := int64(0)
		if elapsed := now.Sub(lastTick); elapsed > 0 {
			rate = int64(float64(sent-lastBytes) / elapsed.Seconds())
		}
		lastTick, lastBytes = now, sent
		if rate > peak {
			peak = rate
		}
		progress(DirectSendProgress{
			Bytes:          sent,
			Total:          plan.TotalBytes(),
			EntriesDone:    entriesDone,
			EntriesTotal:   plan.Count(),
			Current:        current,
			BytesPerSecond: rate,
		})
	}

	windowsSent := 0
	for {
		if isCancelled() {
			result.State = StateCancelled
			result.Cancelled = true
			result.Reason = "cancelled"
			result.Message = "The transfer was cancelled."
			return result
		}
		window, sources, err := reader.Next()
		if err != nil {
			return fail("cache_unavailable", "Paxclip could not read back the file list.")
		}
		if window == nil {
			break
		}
		if err := WriteControl(conn, FrameManifestPart, window); err != nil {
			return fail(directFailure(err, cancelled))
		}
		// Exactly one ack per window: the sender frees the window on it (ADR §7.1).
		ackFrame, err := readFrameSkippingPing(conn)
		if err != nil {
			return fail(directFailure(err, cancelled))
		}
		if ackFrame.Type != FrameManifestWindowAck {
			return fail("window_ack_invalid", "The other device sent an unusable acknowledgement.")
		}
		var windowAck ManifestWindowAck
		if err := DecodeControl(ackFrame, &windowAck); err != nil {
			return fail("window_ack_invalid", "The other device sent an unusable acknowledgement.")
		}
		if err := validateWindowAck(&windowAck, window); err != nil {
			return fail("window_ack_invalid", "The other device sent an unusable acknowledgement.")
		}

		result.State = StateTransferring
		for index := range window.Entries {
			entry := window.Entries[index]
			if entry.IsDirectory() {
				continue
			}
			source := ""
			if index < len(sources) {
				source = sources[index]
			}
			if err := sendDirectFile(conn, plan, entry, source, windowAck.ChunksFor(entry.Index), &sent, isCancelled, func() { report(entry.RelativePath) }); err != nil {
				if isCancelled() {
					result.State = StateCancelled
					result.Cancelled = true
					result.Reason = "cancelled"
					result.Message = "The transfer was cancelled."
					return result
				}
				return fail(directFailure(err, cancelled))
			}
			entriesDone++
		}
		windowsSent++
	}

	end, err := plan.BuildEnd(windowsSent)
	if err != nil {
		return fail("cache_unavailable", "Paxclip could not read back the file list.")
	}
	if err := WriteControl(conn, FrameManifestEnd, end); err != nil {
		return fail(directFailure(err, cancelled))
	}
	result.State = StateVerifying
	report("")

	SetDeadline(conn, 120*time.Second)
	for {
		frame, err := ReadFrame(conn)
		if err != nil {
			return fail("peer_closed", "The other device closed the connection before confirming the transfer.")
		}
		switch frame.Type {
		case FramePing:
			_ = WriteControl(conn, FramePong, map[string]any{})
			continue
		case FrameError:
			var failure Failure
			_ = DecodeControl(frame, &failure)
			return fail(defaultString(failure.Reason, "peer_error"), defaultString(failure.Message, "The other device reported a problem."))
		case FrameCancel:
			result.State = StateCancelled
			result.Cancelled = true
			result.Reason = "cancelled_by_peer"
			result.Message = "The other device cancelled the transfer."
			return result
		case FrameTaskState:
			var state TaskState
			if err := DecodeControl(frame, &state); err != nil {
				continue
			}
			if state.State == StateCompleted {
				result.State = StateCompleted
				result.Succeeded = true
				result.Bytes = sent
				result.Message = plan.Offer.RootName
				result.Summary = plan.Offer.RootName + " · " + itoa(plan.FileCount()) + " file(s)"
				return result
			}
			if state.State == StateFailed {
				return fail(defaultString(state.Reason, "not_completed"), defaultString(state.Message, "The other device could not finish the transfer."))
			}
			if state.State == StateCancelled {
				result.State = StateCancelled
				result.Cancelled = true
				result.Reason = "cancelled_by_peer"
				return result
			}
			continue
		default:
			continue
		}
	}
}

// sendDirectFile streams one file and finishes it with ENTRY_COMPLETE. The rolling digest covers
// every byte of the file even when chunks are skipped because the receiver already has them.
func sendDirectFile(conn io.ReadWriteCloser, plan *StreamPlan, entry StreamEntry, source string, alreadySent []int, sent *int64, isCancelled func() bool, tick func()) error {
	if source == "" {
		return errors.New("source_missing: an entry has no local file")
	}
	size, modified, ok := TryStat(source)
	if !ok {
		return fmt.Errorf("source_missing: %s", source)
	}
	if size != entry.Size || (entry.ModifiedUnix != 0 && modified != entry.ModifiedUnix) {
		// ADR-004: without a pre-hash the stat snapshot is the best "did it change?" probe.
		return errors.New("source_changed: a file changed after the offer was made")
	}
	skip := map[int]bool{}
	for _, chunk := range alreadySent {
		skip[chunk] = true
	}

	file, err := os.Open(source)
	if err != nil {
		return fmt.Errorf("source_unreadable: %s", err.Error())
	}
	defer file.Close()

	chunkSize := plan.Offer.ChunkSize
	if chunkSize <= 0 {
		chunkSize = DefaultChunkSize
	}
	chunks := 1
	if entry.Size > 0 {
		chunks = int((entry.Size + int64(chunkSize) - 1) / int64(chunkSize))
	}
	hasher := sha256.New()
	buffer := make([]byte, chunkSize)
	for chunk := 0; chunk < chunks; chunk++ {
		if isCancelled() {
			return errors.New("cancelled")
		}
		length := int64(chunkSize)
		if remaining := entry.Size - int64(chunk)*int64(chunkSize); remaining < length {
			length = remaining
		}
		if length < 0 {
			length = 0
		}
		data := buffer[:int(length)]
		if _, err := file.ReadAt(data, int64(chunk)*int64(chunkSize)); err != nil && !errors.Is(err, io.EOF) {
			return fmt.Errorf("source_unreadable: %s", err.Error())
		}
		hasher.Write(data)
		if skip[chunk] {
			continue
		}
		if err := WriteChunkFrame(conn, entry.Index, chunk, data); err != nil {
			return err
		}
		*sent += length
		tick()
	}

	complete := map[string]any{
		"entry":         entry.Index,
		"ok":            true,
		"sha256":        hex.EncodeToString(hasher.Sum(nil)),
		"size":          size,
		"modified_unix": modified,
	}
	if err := WriteControl(conn, FrameEntryComplete, complete); err != nil {
		return err
	}
	return nil
}

// readFrameSkippingPing answers keep-alive frames while waiting for the next real message, so a peer
// that pings during a long window does not look like a protocol error.
func readFrameSkippingPing(conn io.ReadWriter) (Frame, error) {
	for {
		frame, err := ReadFrame(conn)
		if err != nil {
			return Frame{}, err
		}
		if frame.Type == FramePing {
			_ = WriteControl(conn, FramePong, map[string]any{})
			continue
		}
		return frame, nil
	}
}

func directFailure(err error, cancelled <-chan struct{}) (string, string) {
	if cancelled != nil {
		select {
		case <-cancelled:
			return "cancelled", "The transfer was cancelled."
		default:
		}
	}
	if err == nil {
		return "failed", "The direct send did not finish."
	}
	if errors.Is(err, context.DeadlineExceeded) {
		return "timeout", "The other device stopped answering."
	}
	if errors.Is(err, io.EOF) || errors.Is(err, io.ErrUnexpectedEOF) {
		return "disconnected", "The other device closed the connection."
	}
	reason := "connection_failed"
	message := "The direct send could not finish: " + err.Error()
	if errors.Is(err, os.ErrPermission) {
		reason = "destination_unwritable"
	}
	return reason, message
}
