package filetransfer

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

// vectorFile resolves a shared vector file from tools/file-transfer-vectors.
func vectorFile(t *testing.T, name string) string {
	t.Helper()
	path := filepath.Join("..", "..", "..", "tools", "file-transfer-vectors", name)
	if _, err := os.Stat(path); err != nil {
		t.Fatalf("shared vector file is missing: %s", path)
	}
	return path
}

func TestFrameNumbersMatchContract(t *testing.T) {
	expected := map[byte]string{
		1: "HELLO", 2: "HELLO_ACK", 3: "MANIFEST", 4: "MANIFEST_RESULT",
		5: "CHUNK_REQUEST", 6: "CHUNK_DATA", 7: "CHUNK_RESULT", 8: "ENTRY_COMPLETE",
		9: "TASK_STATE", 10: "CANCEL", 11: "ERROR", 12: "PING", 13: "PONG",
		14: "PAIR_PROOF", 15: "PAIR_RESULT", 16: "PAIR_ACCEPTED",
		21: "OFFER", 22: "OFFER_RESULT", 23: "MANIFEST_PART", 24: "MANIFEST_WINDOW_ACK", 25: "MANIFEST_END",
	}
	actual := map[byte]string{
		FrameHello: "HELLO", FrameHelloAck: "HELLO_ACK", FrameManifest: "MANIFEST",
		FrameManifestResult: "MANIFEST_RESULT", FrameChunkRequest: "CHUNK_REQUEST",
		FrameChunkData: "CHUNK_DATA", FrameChunkResult: "CHUNK_RESULT",
		FrameEntryComplete: "ENTRY_COMPLETE", FrameTaskState: "TASK_STATE", FrameCancel: "CANCEL",
		FrameError: "ERROR", FramePing: "PING", FramePong: "PONG", FramePairProof: "PAIR_PROOF",
		FramePairResult: "PAIR_RESULT", FramePairAccepted: "PAIR_ACCEPTED",
		FrameOffer: "OFFER", FrameOfferResult: "OFFER_RESULT", FrameManifestPart: "MANIFEST_PART",
		FrameManifestWindowAck: "MANIFEST_WINDOW_ACK", FrameManifestEnd: "MANIFEST_END",
	}
	for number, name := range expected {
		if actual[number] != name {
			t.Fatalf("frame %d must be %s, Go says %q", number, name, actual[number])
		}
	}
	if len(actual) != len(expected) {
		t.Fatalf("the Go frame table has %d entries, the contract has %d", len(actual), len(expected))
	}
}

func TestOfferVectors(t *testing.T) {
	data, err := os.ReadFile(vectorFile(t, "offer-cases.json"))
	if err != nil {
		t.Fatalf("read offer vectors: %v", err)
	}
	var root struct {
		Cases []struct {
			Name   string `json:"name"`
			Offer  Offer  `json:"offer"`
			Expect struct {
				OK     bool   `json:"ok"`
				Reason string `json:"reason"`
			} `json:"expect"`
		} `json:"cases"`
	}
	if err := json.Unmarshal(data, &root); err != nil {
		t.Fatalf("decode offer vectors: %v", err)
	}
	if len(root.Cases) == 0 {
		t.Fatal("offer vectors are empty")
	}
	now := NowUnixMs()
	for _, testCase := range root.Cases {
		offer := testCase.Offer
		reason, _ := offer.Validate(V2Limits(), now, nil)
		if testCase.Expect.OK {
			if reason != "" {
				t.Fatalf("%s: expected ok, refused with %q", testCase.Name, reason)
			}
			continue
		}
		if reason != testCase.Expect.Reason {
			t.Fatalf("%s: expected %q, got %q", testCase.Name, testCase.Expect.Reason, reason)
		}
	}
}

func TestStreamManifestVectors(t *testing.T) {
	data, err := os.ReadFile(vectorFile(t, "stream-manifest-cases.json"))
	if err != nil {
		t.Fatalf("read stream vectors: %v", err)
	}
	var root struct {
		Cases []struct {
			Name    string           `json:"name"`
			Windows []ManifestWindow `json:"windows"`
			End     ManifestEnd      `json:"end"`
			Expect  struct {
				OK     bool   `json:"ok"`
				Reason string `json:"reason"`
			} `json:"expect"`
		} `json:"cases"`
	}
	if err := json.Unmarshal(data, &root); err != nil {
		t.Fatalf("decode stream vectors: %v", err)
	}
	if len(root.Cases) == 0 {
		t.Fatal("stream vectors are empty")
	}
	for _, testCase := range root.Cases {
		index := NewStreamIndex(V2Limits())
		reason := ""
		for position := range testCase.Windows {
			if _, refused, _ := index.AppendWindow(&testCase.Windows[position]); refused != "" {
				reason = refused
				break
			}
		}
		if reason == "" {
			reason, _ = index.Finish(&testCase.End)
		}
		if testCase.Expect.OK {
			if reason != "" {
				t.Fatalf("%s: expected ok, refused with %q", testCase.Name, reason)
			}
			if digest := index.ComputeDigest(); digest != testCase.End.ManifestDigest {
				t.Fatalf("%s: digest %s, vector says %s", testCase.Name, digest, testCase.End.ManifestDigest)
			}
			continue
		}
		if reason != testCase.Expect.Reason {
			t.Fatalf("%s: expected %q, got %q", testCase.Name, testCase.Expect.Reason, reason)
		}
	}
}

func TestStreamIndexAcceptsEmptyFile(t *testing.T) {
	index := NewStreamIndex(V2Limits())
	window := ManifestWindow{Window: 0, Entries: []StreamEntry{
		{EntryID: EntryIDFor("empty.txt"), RelativePath: "empty.txt", Type: EntryFile, Size: 0, ModifiedUnix: 1765000000},
	}}
	if _, reason, message := index.AppendWindow(&window); reason != "" {
		t.Fatalf("zero byte file refused: %s %s", reason, message)
	}
	if reason, _ := index.Finish(&(ManifestEnd{
		TotalFiles: 1, TotalDirectories: 0, TotalBytes: 0, Windows: 1, ManifestDigest: index.ComputeDigest(),
	})); reason != "" {
		t.Fatalf("zero byte transfer refused: %s", reason)
	}
}

func TestWindowsStayInsideTheContract(t *testing.T) {
	root := t.TempDir()
	plan := NewStreamPlan("", 0)
	defer plan.Close()
	for index := 0; index < 1200; index++ {
		entry := StreamEntry{
			EntryID:      EntryIDFor("folder/file-" + itoa(index) + ".bin"),
			RelativePath: "folder/file-" + itoa(index) + ".bin",
			Type:         EntryFile,
			Size:         int64(1024 * index),
			ModifiedUnix: 1765000000,
		}
		if err := plan.Add(entry, filepath.Join(root, "file-"+itoa(index)+".bin")); err != nil {
			t.Fatalf("add row: %v", err)
		}
	}
	reader, err := plan.Windows()
	if err != nil {
		t.Fatalf("open window reader: %v", err)
	}
	defer reader.Close()
	windows := 0
	seen := 0
	for {
		window, _, err := reader.Next()
		if err != nil {
			t.Fatalf("next window: %v", err)
		}
		if window == nil {
			break
		}
		if len(window.Entries) > ManifestWindowMaximumEntries {
			t.Fatalf("window %d holds %d entries, the ceiling is %d", window.Window, len(window.Entries), ManifestWindowMaximumEntries)
		}
		encoded, err := json.Marshal(window)
		if err != nil {
			t.Fatalf("encode window: %v", err)
		}
		if len(encoded) > ManifestWindowMaximumBytes {
			t.Fatalf("window %d is %d bytes, the ceiling is %d", window.Window, len(encoded), ManifestWindowMaximumBytes)
		}
		if window.Window != windows {
			t.Fatalf("window numbers must be dense: got %d, expected %d", window.Window, windows)
		}
		windows++
		seen += len(window.Entries)
	}
	if seen != 1200 {
		t.Fatalf("windows carried %d entries, expected 1200", seen)
	}
	if windows < 2 {
		t.Fatalf("1200 entries must not fit in one window, got %d", windows)
	}
}

func TestSpilledTableMatchesMemory(t *testing.T) {
	root := t.TempDir()
	memory := NewStreamPlan("", 1000)
	defer memory.Close()
	spilled := NewStreamPlan("", 4)
	defer spilled.Close()

	for index := 0; index < 40; index++ {
		entry := StreamEntry{
			EntryID:      EntryIDFor("big/file-" + itoa(index)),
			RelativePath: "big/file-" + itoa(index),
			Type:         EntryFile,
			Size:         int64(index * 10),
			ModifiedUnix: 1765000000,
		}
		if err := memory.Add(entry, filepath.Join(root, "file-"+itoa(index))); err != nil {
			t.Fatalf("add to memory table: %v", err)
		}
		if err := spilled.Add(entry, filepath.Join(root, "file-"+itoa(index))); err != nil {
			t.Fatalf("add to spilled table: %v", err)
		}
	}
	if spilled.Spilled() != true {
		t.Fatal("a 40-row table with a 4-row threshold must reach disk")
	}
	if memory.Spilled() {
		t.Fatal("a 40-row table with a 1000-row threshold must stay in memory")
	}
	memoryEnd, err := memory.BuildEnd(2)
	if err != nil {
		t.Fatalf("memory end: %v", err)
	}
	spilledEnd, err := spilled.BuildEnd(2)
	if err != nil {
		t.Fatalf("spilled end: %v", err)
	}
	if memoryEnd.ManifestDigest != spilledEnd.ManifestDigest {
		t.Fatalf("digest changed when the table moved to disk: %s vs %s", memoryEnd.ManifestDigest, spilledEnd.ManifestDigest)
	}
	if memoryEnd.TotalFiles != spilledEnd.TotalFiles || memoryEnd.TotalBytes != spilledEnd.TotalBytes {
		t.Fatalf("spilled counters differ: %+v vs %+v", memoryEnd, spilledEnd)
	}

	reader, err := spilled.Windows()
	if err != nil {
		t.Fatalf("spilled windows: %v", err)
	}
	defer reader.Close()
	count := 0
	for {
		window, _, err := reader.Next()
		if err != nil {
			t.Fatalf("spilled window: %v", err)
		}
		if window == nil {
			break
		}
		count += len(window.Entries)
	}
	if count != 40 {
		t.Fatalf("spilled table lost rows: %d", count)
	}
}
