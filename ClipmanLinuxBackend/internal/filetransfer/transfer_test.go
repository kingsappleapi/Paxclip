package filetransfer

import (
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"
)

func newTestService(t *testing.T, directory string) *Service {
	t.Helper()
	settings := DefaultSettings()
	service, err := NewService(directory, settings)
	if err != nil {
		t.Fatalf("NewService: %v", err)
	}
	t.Cleanup(service.Stop)
	return service
}

func waitFor(t *testing.T, timeout time.Duration, condition func() bool) bool {
	t.Helper()
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		if condition() {
			return true
		}
		time.Sleep(20 * time.Millisecond)
	}
	return false
}

func TestIdentityIsStableAndPinDerived(t *testing.T) {
	directory := t.TempDir()
	first, err := LoadOrCreateIdentity(directory, "Test Device")
	if err != nil {
		t.Fatalf("LoadOrCreateIdentity: %v", err)
	}
	if len(first.Pin) != 64 {
		t.Fatalf("pin must be 64 hex characters, got %d", len(first.Pin))
	}
	if first.DeviceID != DeviceIDFor(first.Pin) {
		t.Fatalf("device id must derive from the pin")
	}
	second, err := LoadOrCreateIdentity(directory, "Renamed Device")
	if err != nil {
		t.Fatalf("reload: %v", err)
	}
	if second.Pin != first.Pin {
		t.Fatalf("reloading must keep the same certificate")
	}
	if second.Name != "Renamed Device" {
		t.Fatalf("name was not updated: %q", second.Name)
	}
}

func TestPairWithCodeAndTextTransfer(t *testing.T) {
	receiver := newTestService(t, t.TempDir())
	sender := newTestService(t, t.TempDir())

	received := make(chan ReceivedEvent, 4)
	receiver.OnReceived(func(event ReceivedEvent) bool {
		received <- event
		return true
	})

	code, _, err := receiver.BeginPairing()
	if err != nil {
		t.Fatalf("BeginPairing: %v", err)
	}
	result := sender.PairWithAddress("127.0.0.1", receiver.Port(), code)
	if !result.Succeeded {
		t.Fatalf("pairing failed: %s %s", result.Reason, result.Message)
	}
	if len(sender.Devices()) != 1 || !sender.Devices()[0].Paired {
		t.Fatalf("sender did not store the pairing: %#v", sender.Devices())
	}

	if _, err := sender.QueueText("hello from the Linux side"); err != nil {
		t.Fatalf("QueueText: %v", err)
	}
	var event ReceivedEvent
	select {
	case event = <-received:
	case <-time.After(15 * time.Second):
		t.Fatalf("text transfer timed out; activities: %#v", sender.Activities())
	}
	if event.Text != "hello from the Linux side" {
		t.Fatalf("unexpected text: %q", event.Text)
	}
	if !waitFor(t, 5*time.Second, func() bool {
		for _, activity := range sender.Activities() {
			if activity.State == StateCompleted {
				return true
			}
		}
		return false
	}) {
		t.Fatalf("sender never completed: %#v", sender.Activities())
	}
}

func TestFileTransferWritesVerifiesAndPublishes(t *testing.T) {
	sourceRoot := t.TempDir()
	sub := filepath.Join(sourceRoot, "folder")
	if err := os.MkdirAll(sub, 0700); err != nil {
		t.Fatal(err)
	}
	content := []byte("line one\nline two\n")
	if err := os.WriteFile(filepath.Join(sub, "sample.txt"), content, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(sourceRoot, "second.bin"), []byte{0, 1, 2, 3}, 0600); err != nil {
		t.Fatal(err)
	}

	receiver := newTestService(t, t.TempDir())
	sender := newTestService(t, t.TempDir())
	events := make(chan ReceivedEvent, 2)
	receiver.OnReceived(func(event ReceivedEvent) bool {
		events <- event
		return true
	})
	code, _, err := receiver.BeginPairing()
	if err != nil {
		t.Fatal(err)
	}
	if result := sender.PairWithAddress("127.0.0.1", receiver.Port(), code); !result.Succeeded {
		t.Fatalf("pairing failed: %s %s", result.Reason, result.Message)
	}
	selection := []string{filepath.Join(sub, "sample.txt"), filepath.Join(sourceRoot, "second.bin")}
	if _, err := sender.QueueFiles(selection); err != nil {
		t.Fatalf("QueueFiles: %v", err)
	}
	var event ReceivedEvent
	select {
	case event = <-events:
	case <-time.After(20 * time.Second):
		t.Fatalf("file transfer timed out; activities: %#v", sender.Activities())
	}
	if len(event.Paths) != 2 {
		t.Fatalf("expected two published paths, got %#v", event.Paths)
	}
	for _, path := range event.Paths {
		if _, err := os.Stat(path); err != nil {
			t.Fatalf("published path missing: %s", path)
		}
	}
	receivedText, err := os.ReadFile(filepath.Join(filepath.Dir(event.Paths[0]), "sample.txt"))
	if err != nil {
		// Flat layout publishes both files into the task folder; locate by base name instead.
		for _, path := range event.Paths {
			if filepath.Base(path) == "sample.txt" {
				receivedText, err = os.ReadFile(path)
			}
		}
	}
	if err != nil || string(receivedText) != string(content) {
		t.Fatalf("received content mismatch: %q err=%v", receivedText, err)
	}
	status := receiver.Status()
	if status["paired_count"].(int) != 1 {
		t.Fatalf("receiver should show one paired device: %#v", status)
	}
}

func TestReceiverRejectsChecksumMismatch(t *testing.T) {
	manifest := NewManifest(NewTransferID(), "did:clipman:cert:test", "Sender", "file.txt", LayoutFlat)
	manifest.Payload = PayloadFiles
	entry := Entry{Index: 0, EntryID: "0", RelativePath: "file.txt", Type: EntryFile, Size: 4}
	manifest.Entries = []Entry{entry}
	manifest.TotalFiles = 1
	manifest.TotalBytes = 4
	manifest.ChunkSize = MinimumChunkSize
	entry.SHA256 = HexSHA256([]byte("good"))
	manifest.Entries[0] = entry

	cache, err := NewCache(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	receiver := NewReceiver(cache, manifest, DefaultLimits(), "did:clipman:cert:test", "Sender")
	if reason, message := receiver.Prepare(); reason != "" {
		t.Fatalf("Prepare: %s %s", reason, message)
	}
	if ok, _, _ := receiver.WriteChunk(0, 0, []byte("evil")); !ok {
		t.Fatalf("chunk should be accepted at the storage layer")
	}
	reason, _ := receiver.CompleteEntry(0)
	if reason != "checksum_mismatch" {
		t.Fatalf("expected checksum_mismatch, got %q", reason)
	}
}

func TestConcurrentTransfersKeepSeparateActivities(t *testing.T) {
	receiver := newTestService(t, t.TempDir())
	sender := newTestService(t, t.TempDir())
	var lock sync.Mutex
	count := 0
	receiver.OnReceived(func(event ReceivedEvent) bool {
		lock.Lock()
		count++
		lock.Unlock()
		return true
	})
	code, _, err := receiver.BeginPairing()
	if err != nil {
		t.Fatal(err)
	}
	if result := sender.PairWithAddress("127.0.0.1", receiver.Port(), code); !result.Succeeded {
		t.Fatalf("pairing failed: %s", result.Message)
	}
	for index := 0; index < 3; index++ {
		if _, err := sender.QueueText("message " + string(rune('A'+index))); err != nil {
			t.Fatalf("QueueText: %v", err)
		}
	}
	if !waitFor(t, 20*time.Second, func() bool {
		lock.Lock()
		defer lock.Unlock()
		return count == 3
	}) {
		t.Fatalf("only %d of 3 transfers arrived", count)
	}
}
func TestDiscoveryFindsAnotherService(t *testing.T) {
	newNamed := func(name string) *Service {
		settings := DefaultSettings()
		settings.DeviceName = name
		service, err := NewService(t.TempDir(), settings)
		if err != nil {
			t.Fatalf("NewService: %v", err)
		}
		t.Cleanup(service.Stop)
		return service
	}
	first := newNamed("Paxclip discovery A")
	second := newNamed("Paxclip discovery B")
	firstName := first.Identity().Name
	secondName := second.Identity().Name
	if firstName == secondName {
		t.Fatalf("test services share the identity name %q", firstName)
	}
	targetID := second.Identity().DeviceID
	if !waitFor(t, 8*time.Second, func() bool {
		first.Probe()
		second.Probe()
		for _, device := range first.Devices() {
			if device.DeviceID == targetID && device.Online {
				return true
			}
		}
		return false
	}) {
		t.Fatalf("mDNS discovery did not find %q; peers=%+v", secondName, first.Devices())
	}
}
