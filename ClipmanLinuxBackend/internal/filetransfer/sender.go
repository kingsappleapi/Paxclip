package filetransfer

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"time"
)

// SendProgress is one progress tick for a transfer.
type SendProgress struct {
	Sent             int64
	Total            int64
	EntryIndex       int
	EntryCount       int
	EntryName        string
	BytesPerSecond   int64
}

// SendResult reports how a send ended.
type SendResult struct {
	Succeeded         bool
	Cancelled         bool
	Reason            string
	Message           string
	PeerDeviceID      string
	PeerName          string
	BytesSent         int64
	PeakBytesPerSecond int64
}

// SendSource transmits a prepared source set to a paired device.
func SendSource(ctx context.Context, identity *Identity, peer PairedDevice, source *SourceSet, cancelled <-chan struct{}, progress func(SendProgress)) SendResult {
	result := SendResult{PeerDeviceID: peer.DeviceID, PeerName: peer.Name}
	if source == nil || source.Manifest == nil {
		result.Reason = "empty_selection"
		result.Message = "There was nothing to send."
		return result
	}
	address := peer.Address
	if address == "" {
		result.Reason = "device_unreachable"
		result.Message = "Paxclip has not seen this device since it was paired."
		return result
	}
	conn, _, err := DialTLS(ctx, address, peer.Port, identity, peer.CertificatePin)
	if err != nil {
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

	hello := Hello{
		Protocol:   ProtocolID,
		Mode:       ModeSend,
		DeviceID:   identity.DeviceID,
		DeviceName: identity.Name,
		TransferID: source.Manifest.TransferID,
	}
	if err := WriteControl(conn, FrameHello, hello); err != nil {
		result.Reason, result.Message = sendFailure(err, cancelled)
		return result
	}
	var ack HelloAck
	if err := ReadControl(conn, FrameHelloAck, &ack); err != nil {
		result.Reason, result.Message = sendFailure(err, cancelled)
		return result
	}
	if !ack.OK {
		result.Reason = defaultString(ack.Reason, "refused")
		result.Message = defaultString(ack.Message, "The other device refused this transfer.")
		if result.Reason == "pair_required" {
			result.Message = "The other device has not paired with this one yet. Pair the devices first."
		}
		return result
	}
	if ack.DeviceID != "" && !equalFold(ack.DeviceID, peer.DeviceID) {
		result.Reason = "device_mismatch"
		result.Message = "The device that answered is not the one you paired with."
		return result
	}
	if ack.DeviceName != "" {
		result.PeerName = ack.DeviceName
	}

	manifest := source.Manifest
	manifest.SourceDeviceID = identity.DeviceID
	manifest.SourceDeviceName = identity.Name
	if manifest.ExpiresUnixMs == 0 {
		manifest.ExpiresUnixMs = NowUnixMs() + 24*60*60*1000
	}
	if err := WriteControl(conn, FrameManifest, manifest); err != nil {
		result.Reason, result.Message = sendFailure(err, cancelled)
		return result
	}
	SetDeadline(conn, 60*time.Second)
	frame, err := ReadFrame(conn)
	if err != nil {
		result.Reason, result.Message = sendFailure(err, cancelled)
		return result
	}
	if frame.Type == FrameError {
		var failure Failure
		_ = DecodeControl(frame, &failure)
		result.Reason = defaultString(failure.Reason, "refused")
		result.Message = defaultString(failure.Message, "The other device refused this transfer.")
		return result
	}
	if frame.Type != FrameManifestResult {
		result.Reason = "protocol_error"
		result.Message = "The other device answered with an unexpected message."
		return result
	}
	var accepted ManifestResult
	if err := DecodeControl(frame, &accepted); err != nil {
		result.Reason = "protocol_error"
		result.Message = "The other device answered with an unreadable message."
		return result
	}
	if !accepted.Accepted {
		result.Reason = defaultString(accepted.Reason, "refused")
		result.Message = defaultString(accepted.Message, "The other device refused this transfer.")
		return result
	}
	if accepted.TransferID != "" && accepted.TransferID != manifest.TransferID {
		result.Reason = "protocol_error"
		result.Message = "The other device mixed up two transfers."
		return result
	}
	resume := map[int]map[int64]bool{}
	for _, item := range accepted.Received {
		chunks := map[int64]bool{}
		for _, chunk := range item.Chunks {
			chunks[chunk] = true
		}
		resume[item.Entry] = chunks
	}

	started := time.Now()
	var sent int64
	var peak int64
	lastTick := started
	lastBytes := int64(0)
	report := func(entryIndex int, entryName string) {
		now := time.Now()
		if progress == nil {
			return
		}
		rate := int64(0)
		if elapsed := now.Sub(lastTick); elapsed > 0 {
			rate = int64(float64(sent-lastBytes) / elapsed.Seconds())
		}
		lastTick, lastBytes = now, sent
		if rate > peak {
			peak = rate
		}
		progress(SendProgress{Sent: sent, Total: manifest.TotalBytes, EntryIndex: entryIndex, EntryCount: len(manifest.Entries), EntryName: entryName, BytesPerSecond: rate})
	}

	for index := range manifest.Entries {
		entry := &manifest.Entries[index]
		if entry.IsDirectory() {
			continue
		}
		localPath, ok := source.Files[index]
		if !ok {
			result.Reason = "source_missing"
			result.Message = "A selected file disappeared before it could be sent."
			return result
		}
		if err := sendEntry(conn, manifest, entry, index, localPath, resume[index], &sent, func() { report(index, filepath.Base(entry.RelativePath)) }, cancelled); err != nil {
			result.Reason, result.Message = sendFailure(err, cancelled)
			return result
		}
	}
	SetDeadline(conn, 60*time.Second)
	for {
		frame, err := ReadFrame(conn)
		if err != nil {
			result.Reason, result.Message = sendFailure(err, cancelled)
			return result
		}
		if frame.Type == FrameError {
			var failure Failure
			_ = DecodeControl(frame, &failure)
			result.Reason = defaultString(failure.Reason, "failed")
			result.Message = defaultString(failure.Message, "The transfer did not complete.")
			return result
		}
		if frame.Type != FrameTaskState {
			continue
		}
		var state TaskState
		if err := DecodeControl(frame, &state); err != nil {
			continue
		}
		if state.State == StateCompleted {
			result.Succeeded = true
			result.BytesSent = sent
			result.PeakBytesPerSecond = peak
			result.Message = manifest.DescribeSummary()
			return result
		}
		if IsTerminal(state.State) {
			result.Reason = defaultString(state.Reason, "failed")
			result.Message = defaultString(state.Message, "The transfer did not complete.")
			return result
		}
	}
}

func sendEntry(conn io.ReadWriteCloser, manifest *Manifest, entry *Entry, entryIndex int, localPath string, already map[int64]bool, sent *int64, tick func(), cancelled <-chan struct{}) error {
	file, err := os.Open(localPath)
	if err != nil {
		return fmt.Errorf("source_unreadable: %s", err.Error())
	}
	defer file.Close()
	chunks := manifest.ChunkCount(entry)
	chunkSize := manifest.ChunkSize
	if chunkSize <= 0 {
		chunkSize = DefaultChunkSize
	}
	buffer := make([]byte, chunkSize)
	for chunk := 0; chunk < chunks; chunk++ {
		if already != nil && already[int64(chunk)] {
			continue
		}
		length := manifest.ChunkLength(entry, chunk)
		data := buffer[:int(length)]
		if _, err := file.ReadAt(data, int64(chunk)*int64(chunkSize)); err != nil && !errors.Is(err, io.EOF) {
			return fmt.Errorf("source_unreadable: %s", err.Error())
		}
		if err := WriteChunkFrame(conn, entryIndex, chunk, data); err != nil {
			return err
		}
		result, err := readChunkResult(conn)
		if err != nil {
			return err
		}
		if !result.OK {
			return fmt.Errorf("%s: %s", defaultString(result.Reason, "chunk_refused"), defaultString(result.Message, "The other device refused a chunk."))
		}
		*sent += int64(length)
		if tick != nil {
			tick()
		}
	}
	if err := WriteControl(conn, FrameEntryComplete, EntryResult{Entry: entryIndex}); err != nil {
		return err
	}
	answer, err := readEntryResult(conn)
	if err != nil {
		return err
	}
	if !answer.OK {
		return fmt.Errorf("%s: %s", defaultString(answer.Reason, "entry_refused"), defaultString(answer.Message, "The other device refused a file."))
	}
	return nil
}

func readChunkResult(reader io.Reader) (ChunkResult, error) {
	for {
		frame, err := ReadFrame(reader)
		if err != nil {
			return ChunkResult{}, err
		}
		switch frame.Type {
		case FrameChunkResult:
			var result ChunkResult
			if err := DecodeControl(frame, &result); err != nil {
				return ChunkResult{}, err
			}
			return result, nil
		case FrameTaskState:
			continue
		case FrameError:
			var failure Failure
			_ = DecodeControl(frame, &failure)
			return ChunkResult{Reason: defaultString(failure.Reason, "failed"), Message: failure.Message}, nil
		default:
			continue
		}
	}
}

func readEntryResult(reader io.Reader) (EntryResult, error) {
	for {
		frame, err := ReadFrame(reader)
		if err != nil {
			return EntryResult{}, err
		}
		switch frame.Type {
		case FrameEntryComplete:
			var result EntryResult
			if err := DecodeControl(frame, &result); err != nil {
				return EntryResult{}, err
			}
			return result, nil
		case FrameTaskState:
			continue
		case FrameError:
			var failure Failure
			_ = DecodeControl(frame, &failure)
			return EntryResult{Reason: defaultString(failure.Reason, "failed"), Message: failure.Message}, nil
		default:
			continue
		}
	}
}

func sendFailure(err error, cancelled <-chan struct{}) (string, string) {
	if cancelled != nil {
		select {
		case <-cancelled:
			return "cancelled", "The transfer was cancelled."
		default:
		}
	}
	if err == nil {
		return "failed", "The transfer did not complete."
	}
	lower := err.Error()
	if errors.Is(err, context.DeadlineExceeded) {
		return "timeout", "The other device stopped answering."
	}
	if errors.Is(err, io.EOF) || errors.Is(err, io.ErrUnexpectedEOF) {
		return "disconnected", "The other device closed the connection."
	}
	return "connection_failed", "The transfer stopped: " + lower
}

// EncodeManifest is used by tests to compare manifests against the shared vectors.
func EncodeManifest(manifest *Manifest) ([]byte, error) {
	return json.Marshal(manifest)
}
