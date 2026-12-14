package filetransfer

import (
	"encoding/json"
	"errors"
	"io"
	"net"
	"path/filepath"
	"time"
)

// OfferPeer is what the receiving side knows about the device that is offering files.
type OfferPeer struct {
	CertificatePin string
	DeviceID       string
	DeviceName     string
	Address        string
	Paired         bool
}

// OfferDecision is the user's answer to an offer: save (optionally opening the folder afterwards)
// or decline. Reason and Message are the refusal copy when Accepted is false.
type OfferDecision struct {
	Accepted             bool
	OpenFolder           bool
	DestinationDirectory string
	Reason               string
	Message              string
}

// OfferApprover shows the offer to the person. Returning nil means nobody answered in time and the
// offer is refused as offer_timeout (ADR-009). previous is the unfinished attempt of the same
// transfer, or nil; it drives the resume hint and the "another folder starts over" warning (ADR-010).
type OfferApprover func(offer Offer, peer OfferPeer, previous *PendingPartRecord) *OfferDecision

// DirectReceiveResult reports how an incoming offer ended.
type DirectReceiveResult struct {
	State           string
	Succeeded       bool
	Cancelled       bool
	Declined        bool
	Reason          string
	Message         string
	TransferID      string
	PeerID          string
	PeerName        string
	Bytes           int64
	Entries         int
	DestinationPath string
	LandingPath     string
	OpenFolder      bool
	PendingParts    []string
	Summary         string
}

// ReceiveDirectOffer runs the receiving half of a direct send. Nothing touches the disk before the
// person pressed Save: the writer is created only after OFFER_RESULT{accepted:true} went out
// (ADR §7.4).
func ReceiveDirectOffer(conn net.Conn, hello Hello, identity *Identity, approver OfferApprover, pending *PendingPartsStore, limits Limits, peer OfferPeer, progress func(DirectSendProgress)) (result DirectReceiveResult) {
	result = DirectReceiveResult{State: StateCreated, PeerID: hello.DeviceID, PeerName: hello.DeviceName}
	if limits.MaximumEntries <= 0 {
		limits = V2Limits()
	}
	if identity == nil || conn == nil {
		result.State = StateFailed
		result.Reason = "hello_invalid"
		result.Message = "The connecting device did not identify itself."
		return result
	}

	// A failed or cancelled session leaves part files behind: hand them to the caller so they reach
	// the pending ledger instead of becoming invisible litter (ADR-006).
	var writer *DirectWriter
	defer func() {
		if writer != nil {
			writer.Close()
			if !result.Succeeded {
				result.PendingParts = writer.PartsOnDisk()
			}
		}
	}()

	fail := func(reason, message string) DirectReceiveResult {
		result.State = StateFailed
		result.Reason = reason
		result.Message = message
		return result
	}
	refuse := func(reason, message string) DirectReceiveResult {
		_ = WriteControl(conn, FrameOfferResult, OfferResult{Accepted: false, Reason: reason, Message: message})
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

	// ADR-011: the identity the sender claims must be derived from its own certificate.
	if peer.CertificatePin != "" {
		expected := DeviceIDFor(peer.CertificatePin)
		if hello.DeviceID != "" && expected != "" && !equalFold(expected, hello.DeviceID) {
			return fail("device_id_mismatch", "The device claimed an identity its certificate does not back.")
		}
	}

	ack := HelloAck{
		Protocol:     ProtocolIDV2,
		Mode:         ModeTransfer,
		OK:           true,
		DeviceID:     identity.DeviceID,
		DeviceName:   identity.Name,
		Capabilities: Capabilities(),
	}
	if err := WriteControl(conn, FrameHelloAck, ack); err != nil {
		return fail("connection_failed", "Paxclip could not answer the offer.")
	}

	frame, err := readOfferFrame(conn)
	if err != nil {
		return fail("connection_failed", "Paxclip could not read the offer.")
	}
	if frame.Type != FrameOffer {
		return fail("unexpected_frame", "The other device sent a message this version did not expect.")
	}
	var offer Offer
	if err := json.Unmarshal(frame.Payload, &offer); err != nil {
		return refuse("offer_invalid", "The offer could not be read.")
	}
	result.TransferID = offer.TransferID

	now := NowUnixMs()
	if reason, message := offer.Validate(limits, now, nil); reason != "" {
		// A refused offer creates no task and touches no disk (ADR §7.4).
		outcome := refuse(reason, message)
		if reason == "offer_expired" {
			outcome.State = StateExpired
		}
		return outcome
	}

	result.State = StateOffered
	previous := (*PendingPartRecord)(nil)
	if pending != nil {
		previous = pending.Find(offer.TransferID, now)
	}
	var decision *OfferDecision
	if approver != nil {
		decision = approver(offer, peer, previous)
	}
	if decision == nil || !decision.Accepted {
		if decision == nil {
			return refuse("offer_timeout", "Nobody answered this offer in time.")
		}
		reason := defaultString(decision.Reason, "user_declined")
		message := defaultString(decision.Message, "The other person declined this transfer.")
		return refuse(reason, message)
	}
	chosen := decision.DestinationDirectory
	if chosen == "" {
		return refuse("destination_unavailable", "There is no folder to save this transfer into.")
	}
	if _, err := filepath.Abs(chosen); err != nil {
		return refuse("destination_unavailable", "That folder cannot be used to save this transfer.")
	}

	landing, rootName, err := resolveLanding(offer, chosen, previous)
	if err != nil {
		return refuse("destination_unavailable", "Paxclip could not find a free name for the received files.")
	}

	if available, ok := AvailableBytes(chosen); ok {
		if reason, message := offer.Validate(limits, NowUnixMs(), &available); reason != "" {
			return refuse(reason, message)
		}
	}

	accepted := OfferResult{Accepted: true}
	if offer.IsSingleRoot() {
		accepted.LandingName = rootName
	}
	if err := WriteControl(conn, FrameOfferResult, accepted); err != nil {
		return fail("connection_failed", "Paxclip could not accept the offer.")
	}

	writer, err = NewDirectWriter(chosen, rootName, offer.IsSingleRoot(), offer.ChunkSize)
	if err != nil {
		writer = nil
		return fail("destination_unavailable", "Paxclip could not prepare the destination folder.")
	}

	result.State = StateAccepted
	result.DestinationPath = landing
	result.LandingPath = landing
	result.OpenFolder = decision.OpenFolder
	index := NewStreamIndex(limits)
	var received int64
	entriesDone := 0

	report := func(current string) {
		if progress == nil {
			return
		}
		total := int64(0)
		if offer.BytesEstimate != nil {
			total = *offer.BytesEstimate
		}
		progress(DirectSendProgress{Bytes: received, Total: total, EntriesDone: entriesDone, EntriesTotal: 0, Current: current})
	}

	failWithError := func(reason, message string) DirectReceiveResult {
		_ = WriteControl(conn, FrameError, Failure{Reason: reason, Message: message})
		return fail(reason, message)
	}

	SetDeadline(conn, 2*time.Minute)
	for {
		frame, err := ReadFrame(conn)
		if err != nil {
			if errors.Is(err, io.EOF) || errors.Is(err, io.ErrUnexpectedEOF) {
				return fail("peer_closed", "The other device closed the connection before the file list ended.")
			}
			return fail("connection_failed", "The connection to the other device was lost.")
		}
		switch frame.Type {
		case FramePing:
			_ = WriteControl(conn, FramePong, map[string]any{})
			continue
		case FrameCancel:
			result.State = StateCancelled
			result.Cancelled = true
			result.Reason = "cancelled_by_peer"
			result.Message = "The other device cancelled the transfer."
			return result
		case FrameError:
			var failure Failure
			_ = DecodeControl(frame, &failure)
			return fail(defaultString(failure.Reason, "peer_error"), defaultString(failure.Message, "The other device reported a problem."))
		case FrameManifestPart:
			var window ManifestWindow
			if err := DecodeControl(frame, &window); err != nil {
				return failWithError("manifest_invalid", "The file list could not be read.")
			}
			firstIndex, reason, message := index.AppendWindow(&window)
			if reason != "" {
				return failWithError(reason, message)
			}
			ack := ManifestWindowAck{Window: window.Window}
			for position := firstIndex; position < index.Count(); position++ {
				entry, _ := index.Get(position)
				if reason, message := writer.Prepare(entry); reason != "" {
					return failWithError(reason, message)
				}
				if entry.IsDirectory() {
					continue
				}
				resumeOffset, reason, message := writer.Open(entry)
				if reason != "" {
					return failWithError(reason, message)
				}
				if resumeOffset <= 0 {
					continue
				}
				chunkSize := offer.ChunkSize
				if chunkSize <= 0 {
					chunkSize = DefaultChunkSize
				}
				have := int(resumeOffset / int64(chunkSize))
				chunks := make([]int, 0, have)
				for chunk := 0; chunk < have; chunk++ {
					chunks = append(chunks, chunk)
				}
				ack.Received = append(ack.Received, WindowAckEntry{Entry: entry.Index, Chunks: chunks})
				received += resumeOffset
			}
			ack.BytesReceived = received
			if err := writeTrimmedAck(conn, &ack); err != nil {
				return failWithError("connection_failed", "Paxclip could not answer the file list.")
			}
			report("")
			result.State = StateTransferring

			// Every declared file in this window must complete before the next window.
			reason, message, ok := readDirectWindow(conn, writer, index, firstIndex, &received, &entriesDone, report, offer)
			if !ok {
				return failWithError(reason, message)
			}
			continue
		case FrameManifestEnd:
			var end ManifestEnd
			if err := DecodeControl(frame, &end); err != nil {
				return failWithError("manifest_invalid", "The file list could not be read.")
			}
			if reason, message := index.Finish(&end); reason != "" {
				return failWithError(reason, message)
			}
			if reason, message := writer.CheckSpace(end.TotalBytes-received, true); reason != "" {
				return failWithError(reason, message)
			}
			result.State = StateCompleted
			result.Succeeded = true
			result.Bytes = received
			result.Entries = index.FileCount()
			result.Summary = offer.RootName + " · " + itoa(index.FileCount()) + " file(s)"
			_ = WriteControl(conn, FrameTaskState, TaskState{
				TransferID:    offer.TransferID,
				State:         StateCompleted,
				BytesReceived: received,
			})
			return result
		case FrameChunkData, FrameEntryComplete:
			// A chunk outside a window means the sender disagreed about the split; the desktop
			// client refuses it the same way.
			return failWithError("chunk_before_declaration", "A file arrived before it was declared.")
		default:
			return failWithError("unexpected_frame", "The other device sent a message this version did not expect.")
		}
	}
}

// readOfferFrame reads the OFFER, answering PING while it waits.
func readOfferFrame(conn net.Conn) (Frame, error) {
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

// resolveLanding decides where the selection lands: the recorded path when the same folder resumes
// (ADR-010), otherwise a reserved name that never merges into an existing folder (ADR-006).
func resolveLanding(offer Offer, chosenDirectory string, previous *PendingPartRecord) (landing string, rootName string, err error) {
	if !offer.IsSingleRoot() {
		absolute, absErr := filepath.Abs(chosenDirectory)
		if absErr != nil {
			return "", "", absErr
		}
		return absolute, "", nil
	}
	if previous != nil && len(previous.Parts) > 0 && previous.RootPath != "" && SameDirectory(previous.RootPath, chosenDirectory) {
		return previous.RootPath, filepath.Base(previous.RootPath), nil
	}
	landing, err = ReserveRoot(chosenDirectory, offer.RootName)
	if err != nil {
		return "", "", err
	}
	return landing, filepath.Base(landing), nil
}

// SameDirectory reports whether the recorded landing sits directly in (or is) the chosen folder.
func SameDirectory(rootPath, chosenDirectory string) bool {
	if rootPath == "" || chosenDirectory == "" {
		return false
	}
	left, err := filepath.Abs(rootPath)
	if err != nil {
		return false
	}
	chosen, err := filepath.Abs(chosenDirectory)
	if err != nil {
		return false
	}
	if equalFold(left, chosen) {
		return true
	}
	return equalFold(filepath.Dir(left), chosen)
}

// writeTrimmedAck keeps the acknowledgement inside the 1 MiB control-frame ceiling. Dropping the
// chunk list only makes the sender resend chunks that are already on disk; the writer skips them.
func writeTrimmedAck(conn net.Conn, ack *ManifestWindowAck) error {
	encoded, err := json.Marshal(ack)
	if err != nil {
		return err
	}
	if len(encoded) > ManifestWindowMaximumBytes {
		trimmed := ManifestWindowAck{Window: ack.Window, BytesReceived: ack.BytesReceived}
		return WriteControl(conn, FrameManifestWindowAck, trimmed)
	}
	return WriteControl(conn, FrameManifestWindowAck, ack)
}

// readDirectWindow consumes chunks and completions until every file of the window is finished.
func readDirectWindow(conn net.Conn, writer *DirectWriter, index *StreamIndex, firstIndex int,
	received *int64, entriesDone *int, report func(string), offer Offer) (reason, message string, ok bool) {
	remaining := map[int]bool{}
	for position := firstIndex; position < index.Count(); position++ {
		entry, _ := index.Get(position)
		if entry.IsDirectory() || writer.IsCompleted(entry.Index) {
			continue
		}
		remaining[entry.Index] = true
	}

	SetDeadline(conn, 2*time.Minute)
	for len(remaining) > 0 {
		frame, err := ReadFrame(conn)
		if err != nil {
			if errors.Is(err, io.EOF) || errors.Is(err, io.ErrUnexpectedEOF) {
				return "peer_closed", "The other device closed the connection part way through.", false
			}
			return "connection_failed", "The connection to the other device was lost.", false
		}
		switch frame.Type {
		case FramePing:
			_ = WriteControl(conn, FramePong, map[string]any{})
			continue
		case FrameCancel:
			return "cancelled_by_peer", "The other device cancelled the transfer.", false
		case FrameError:
			var failure Failure
			_ = DecodeControl(frame, &failure)
			return defaultString(failure.Reason, "peer_error"), defaultString(failure.Message, "The other device reported a problem."), false
		case FrameChunkData:
			entryIndex, chunkIndex, data, err := ParseChunkFrame(frame)
			if err != nil {
				return "chunk_invalid", "A chunk frame was malformed.", false
			}
			entry, found := index.Get(entryIndex)
			if !found {
				return "chunk_before_declaration", "A file arrived before it was declared.", false
			}
			if reason, message := writer.WriteChunk(entry, chunkIndex, data); reason != "" {
				return reason, message, false
			}
			*received += int64(len(data))
			report(entry.RelativePath)
			if offer.BytesEstimate != nil {
				needed := *offer.BytesEstimate - *received
				if needed > 0 {
					if reason, message := writer.CheckSpace(needed, false); reason != "" {
						return reason, message, false
					}
				}
			}
			continue
		case FrameEntryComplete:
			var complete struct {
				Entry        int    `json:"entry"`
				OK           bool   `json:"ok"`
				SHA256       string `json:"sha256"`
				Size         int64  `json:"size"`
				ModifiedUnix int64  `json:"modified_unix"`
				Message      string `json:"message"`
			}
			if err := DecodeControl(frame, &complete); err != nil {
				return "entry_incomplete", "A file ended with an unreadable message.", false
			}
			if !complete.OK {
				return "entry_rejected", defaultString(complete.Message, "The other device could not send a file."), false
			}
			entry, found := index.Get(complete.Entry)
			if !found {
				return "chunk_before_declaration", "A file completed before it was declared.", false
			}
			if reason, message := writer.Complete(entry, complete.SHA256, complete.Size, complete.ModifiedUnix); reason != "" {
				return reason, message, false
			}
			delete(remaining, entry.Index)
			*entriesDone = *entriesDone + 1
			report(entry.RelativePath)
			continue
		default:
			return "unexpected_frame", "The other device sent a message this version did not expect.", false
		}
	}
	return "", "", true
}
