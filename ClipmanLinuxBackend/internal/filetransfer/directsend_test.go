package filetransfer

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func activityByID(t *testing.T, service *Service, id string) Activity {
	t.Helper()
	for _, activity := range service.Activities() {
		if activity.ID == id {
			return activity
		}
	}
	t.Fatalf("activity %s not found: %#v", id, service.Activities())
	return Activity{}
}

func waitForState(t *testing.T, service *Service, id string, states ...string) Activity {
	t.Helper()
	var last Activity
	ok := waitFor(t, 30*time.Second, func() bool {
		last = activityByID(t, service, id)
		for _, state := range states {
			if last.State == state {
				return true
			}
		}
		return false
	})
	if !ok {
		t.Fatalf("activity %s never reached %v, last state %q (%s)", id, states, last.State, last.Error)
	}
	return last
}

// pairTestServices pairs two fresh services through the real pairing handshake.
func pairTestServices(t *testing.T, receiver, sender *Service) {
	t.Helper()
	code, _, err := receiver.BeginPairing()
	if err != nil {
		t.Fatalf("BeginPairing: %v", err)
	}
	result := sender.PairWithAddress("127.0.0.1", receiver.Port(), code)
	if !result.Succeeded {
		t.Fatalf("pairing failed: %s %s", result.Reason, result.Message)
	}
}

func TestDirectSendLandsInChosenFolder(t *testing.T) {
	sourceRoot := t.TempDir()
	folder := filepath.Join(sourceRoot, "相册 2026")
	if err := os.MkdirAll(filepath.Join(folder, "sub"), 0700); err != nil {
		t.Fatal(err)
	}
	first := bytes.Repeat([]byte("clipman-direct-send\n"), 4000) // spans several chunks
	if err := os.WriteFile(filepath.Join(folder, "a.txt"), first, 0600); err != nil {
		t.Fatal(err)
	}
	second := []byte{0, 1, 2, 3, 4, 5}
	if err := os.WriteFile(filepath.Join(folder, "sub", "b.bin"), second, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(folder, "empty.dat"), nil, 0600); err != nil {
		t.Fatal(err)
	}

	receiver := newTestService(t, t.TempDir())
	sender := newTestService(t, t.TempDir())
	pairTestServices(t, receiver, sender)

	destination := t.TempDir()
	var approved OfferRequest
	receiver.OnOffer(func(request OfferRequest) *OfferDecision {
		approved = request
		return &OfferDecision{Accepted: true, DestinationDirectory: destination}
	})

	id, err := sender.QueueDirectSend([]string{folder}, "")
	if err != nil {
		t.Fatalf("QueueDirectSend: %v", err)
	}
	done := waitForState(t, sender, id, StateCompleted, StateFailed, StateDeclined, StateCancelled)
	if done.State != StateCompleted {
		t.Fatalf("direct send did not complete: %s %s", done.State, done.Error)
	}
	if !approved.Paired {
		t.Fatal("the offer must arrive as paired")
	}
	if approved.RootName != "相册 2026" {
		t.Fatalf("offer root name %q", approved.RootName)
	}

	landing := filepath.Join(destination, "相册 2026")
	got, err := os.ReadFile(filepath.Join(landing, "a.txt"))
	if err != nil {
		t.Fatalf("read a.txt: %v", err)
	}
	if !bytes.Equal(got, first) {
		t.Fatalf("a.txt differs: %d bytes vs %d", len(got), len(first))
	}
	if info, err := os.Stat(filepath.Join(landing, "empty.dat")); err != nil || info.Size() != 0 {
		t.Fatalf("zero byte file did not land: %v", err)
	}
	if _, err := os.Stat(filepath.Join(landing, "sub", "b.bin")); err != nil {
		t.Fatalf("nested file did not land: %v", err)
	}
	if matches, _ := filepath.Glob(filepath.Join(landing, "*"+PartSuffixV2)); len(matches) != 0 {
		t.Fatalf("part files survived a completed transfer: %v", matches)
	}
	if _, err := os.Stat(filepath.Join(landing, "a.txt"+PartSuffixV2)); !os.IsNotExist(err) {
		t.Fatal("a part file is still on disk after a completed transfer")
	}

	// The receiving side must record the same outcome, with the direct delivery dimension.
	if !waitFor(t, 10*time.Second, func() bool {
		for _, activity := range receiver.Activities() {
			if activity.Delivery == DeliveryDirect && activity.State == StateCompleted {
				return true
			}
		}
		return false
	}) {
		t.Fatalf("receiver did not record a completed direct transfer: %#v", receiver.Activities())
	}
	if len(receiver.PendingParts()) != 0 {
		t.Fatalf("a completed transfer left pending parts: %#v", receiver.PendingParts())
	}
}

func TestDirectSendDeclinedLeavesNothing(t *testing.T) {
	sourceRoot := t.TempDir()
	folder := filepath.Join(sourceRoot, "报告")
	if err := os.MkdirAll(folder, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(folder, "r.txt"), []byte("hello"), 0600); err != nil {
		t.Fatal(err)
	}

	receiver := newTestService(t, t.TempDir())
	sender := newTestService(t, t.TempDir())
	pairTestServices(t, receiver, sender)

	destination := t.TempDir()
	receiver.OnOffer(func(request OfferRequest) *OfferDecision {
		return &OfferDecision{Accepted: false, Reason: "user_declined"}
	})
	id, err := sender.QueueDirectSend([]string{folder}, "")
	if err != nil {
		t.Fatalf("QueueDirectSend: %v", err)
	}
	done := waitForState(t, sender, id, StateCompleted, StateFailed, StateDeclined, StateCancelled)
	if done.State != StateDeclined {
		t.Fatalf("a declined offer must end in DECLINED, got %q (%s)", done.State, done.Error)
	}
	entries, err := os.ReadDir(destination)
	if err != nil {
		t.Fatal(err)
	}
	if len(entries) != 0 {
		t.Fatalf("a declined offer wrote %d entries into the folder", len(entries))
	}
}

func TestUnpairedOfferIsRefusedBeforeThePrompt(t *testing.T) {
	receiver := newTestService(t, t.TempDir())
	receiver.OnOffer(func(request OfferRequest) *OfferDecision {
		t.Error("the prompt must not open for a refused device")
		return nil
	})
	strangerDirectory := t.TempDir()
	stranger, err := LoadOrCreateIdentity(strangerDirectory, "Stranger")
	if err != nil {
		t.Fatalf("LoadOrCreateIdentity: %v", err)
	}

	conn, _, err := DialTLS(context.Background(), "127.0.0.1", receiver.Port(), stranger, "")
	if err != nil {
		t.Fatalf("dial: %v", err)
	}
	defer conn.Close()
	if err := WriteControl(conn, FrameHello, Hello{Protocol: ProtocolIDV2, Mode: ModeOffer, DeviceID: stranger.DeviceID, DeviceName: stranger.Name, TransferID: NewTransferID()}); err != nil {
		t.Fatalf("hello: %v", err)
	}
	var ack HelloAck
	if err := ReadControl(conn, FrameHelloAck, &ack); err != nil {
		t.Fatalf("hello ack: %v", err)
	}
	if ack.OK {
		t.Fatal("an unpaired device must not be able to offer files by default")
	}
	if ack.Reason != "pair_required" {
		t.Fatalf("expected pair_required, got %q", ack.Reason)
	}
	if !HasCapability(ack.Capabilities, CapabilityOffer) {
		t.Fatal("the refusal must still advertise the capability")
	}
}

func TestDirectWriterResumesFromPartFile(t *testing.T) {
	destination := t.TempDir()
	content := bytes.Repeat([]byte("resume-me"), 40)
	sum := sha256.Sum256(content)
	digest := hex.EncodeToString(sum[:])
	chunkSize := 64
	entry := StreamEntry{EntryID: EntryIDFor("file.bin"), RelativePath: "file.bin", Type: EntryFile, Size: int64(len(content)), ModifiedUnix: 1765000000}

	writer, err := NewDirectWriter(destination, "", false, chunkSize)
	if err != nil {
		t.Fatalf("writer: %v", err)
	}
	if reason, message := writer.Prepare(entry); reason != "" {
		t.Fatalf("prepare: %s %s", reason, message)
	}
	if offset, reason, message := writer.Open(entry); offset != 0 || reason != "" {
		t.Fatalf("first open: %d %s %s", offset, reason, message)
	}
	if reason, message := writer.WriteChunk(entry, 0, content[:chunkSize]); reason != "" {
		t.Fatalf("write chunk 0: %s %s", reason, message)
	}
	writer.Close()

	// A new session must rebuild the digest from the bytes already on disk and continue.
	resumed, err := NewDirectWriter(destination, "", false, chunkSize)
	if err != nil {
		t.Fatalf("resume writer: %v", err)
	}
	defer resumed.Close()
	if reason, message := resumed.Prepare(entry); reason != "" {
		t.Fatalf("resume prepare: %s %s", reason, message)
	}
	offset, reason, message := resumed.Open(entry)
	if reason != "" {
		t.Fatalf("resume open: %s %s", reason, message)
	}
	if offset != int64(chunkSize) {
		t.Fatalf("resume offset %d, expected %d", offset, chunkSize)
	}
	for chunk := 1; chunk*chunkSize < len(content); chunk++ {
		start := chunk * chunkSize
		end := start + chunkSize
		if end > len(content) {
			end = len(content)
		}
		if reason, message := resumed.WriteChunk(entry, chunk, content[start:end]); reason != "" {
			t.Fatalf("write chunk %d: %s %s", chunk, reason, message)
		}
	}
	if !resumed.IsCompleted(entry.Index) {
		if reason, message := resumed.Complete(entry, digest, int64(len(content)), entry.ModifiedUnix); reason != "" {
			t.Fatalf("complete: %s %s", reason, message)
		}
	}
	got, err := os.ReadFile(filepath.Join(destination, "file.bin"))
	if err != nil {
		t.Fatalf("read back: %v", err)
	}
	if !bytes.Equal(got, content) {
		t.Fatal("resumed file differs from the original")
	}
}

func TestPendingPartsLedgerRoundTrip(t *testing.T) {
	directory := t.TempDir()
	part := filepath.Join(directory, "movie.mkv"+PartSuffixV2)
	if err := os.WriteFile(part, []byte("partial"), 0600); err != nil {
		t.Fatal(err)
	}
	store := NewPendingPartsStore(directory)
	store.RetentionMilliseconds = 24 * 3600 * 1000
	now := NowUnixMs()
	store.Add("transfer-1", filepath.Join(directory, "movie"), []string{part}, now)

	reloaded := NewPendingPartsStore(directory)
	reloaded.RetentionMilliseconds = store.RetentionMilliseconds
	reloaded.Load()
	if found := reloaded.Find("transfer-1", now); found == nil || len(found.Parts) != 1 {
		t.Fatalf("the ledger did not survive a restart: %#v", reloaded.Records())
	}
	// A record older than the retention window is swept, part file included.
	if removed := reloaded.Sweep(store.RetentionMilliseconds, now+25*3600*1000); removed != 1 {
		t.Fatalf("sweep removed %d parts, expected 1", removed)
	}
	if _, err := os.Stat(part); !os.IsNotExist(err) {
		t.Fatal("the swept part file is still on disk")
	}
}