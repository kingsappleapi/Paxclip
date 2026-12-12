package filetransfer

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func vectorsDir(t *testing.T) string {
	t.Helper()
	root := os.Getenv("CLIPMAN_REPO_ROOT")
	if root == "" {
		t.Skip("CLIPMAN_REPO_ROOT is not set; cross-client vectors are unavailable")
	}
	dir := filepath.Join(root, "tools", "file-transfer-vectors")
	if _, err := os.Stat(dir); err != nil {
		t.Skipf("vector folder missing: %v", err)
	}
	return dir
}

func TestPathCasesMatchDesktopClient(t *testing.T) {
	dir := vectorsDir(t)
	data, err := os.ReadFile(filepath.Join(dir, "path-cases.json"))
	if err != nil {
		t.Fatal(err)
	}
	var cases struct {
		Valid   []string `json:"valid"`
		Invalid []struct {
			Path   string `json:"path"`
			Reason string `json:"reason"`
		} `json:"invalid"`
	}
	if err := json.Unmarshal(data, &cases); err != nil {
		t.Fatal(err)
	}
	limits := DefaultLimits()
	for _, value := range cases.Valid {
		if reason := ValidateRelativePath(value, limits); reason != "" {
			t.Errorf("expected %q to be accepted, got %s", value, reason)
		}
	}
	for _, item := range cases.Invalid {
		if reason := ValidateRelativePath(item.Path, limits); reason != item.Reason {
			t.Errorf("path %q: expected %s, got %q", item.Path, item.Reason, reason)
		}
	}
}

func TestManifestVectorParsesAndValidates(t *testing.T) {
	dir := vectorsDir(t)
	data, err := os.ReadFile(filepath.Join(dir, "manifest-basic.json"))
	if err != nil {
		t.Fatal(err)
	}
	var manifest Manifest
	if err := json.Unmarshal(data, &manifest); err != nil {
		t.Fatalf("cross-client manifest did not parse: %v", err)
	}
	if manifest.Protocol != ProtocolID {
		t.Fatalf("unexpected protocol %q", manifest.Protocol)
	}
	if reason, message := manifest.Validate(DefaultLimits(), false); reason != "" {
		t.Fatalf("cross-client manifest did not validate: %s (%s)", reason, message)
	}
	if manifest.TotalFiles != 2 || manifest.TotalDirectories != 2 || manifest.TotalBytes != 3 {
		t.Fatalf("unexpected counters: %+v", manifest)
	}
	if len(manifest.Entries) != 4 {
		t.Fatalf("expected four entries, got %d", len(manifest.Entries))
	}
	if !strings.HasPrefix(manifest.Entries[0].RelativePath, manifest.RootName) {
		t.Fatalf("the root folder must be the first entry")
	}
}

func TestManifestDigestDetectsEdits(t *testing.T) {
	dir := vectorsDir(t)
	data, err := os.ReadFile(filepath.Join(dir, "manifest-basic.json"))
	if err != nil {
		t.Fatal(err)
	}
	var manifest Manifest
	if err := json.Unmarshal(data, &manifest); err != nil {
		t.Fatal(err)
	}
	original := manifest.Digest()
	manifest.Entries[2].RelativePath = "资料/renamed.txt"
	if manifest.Digest() == original {
		t.Fatal("a renamed entry must change the digest")
	}

	tampered := strings.Replace(string(data), `"relative_path": "资料/alpha.txt"`, `"relative_path": "资料/alpha2.txt"`, 1)
	var broken Manifest
	if err := json.Unmarshal([]byte(tampered), &broken); err == nil {
		t.Fatal("a manifest edited without a new digest must be refused")
	}
}

func TestZeroByteFileKeepsExplicitSize(t *testing.T) {
	manifest := NewManifest("t1", "device", "DEVICE", "empty.txt", LayoutFlat)
	manifest.TotalFiles = 1
	manifest.Entries = []Entry{{
		EntryID:      "e1",
		RelativePath: "empty.txt",
		Type:         EntryFile,
		Size:         0,
		SHA256:       HexSHA256(nil),
	}}
	data, err := json.Marshal(manifest)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(data), `"size":0`) {
		t.Fatalf("a zero-byte file must keep an explicit size so other clients accept it: %s", string(data))
	}
}

func TestChunkMath(t *testing.T) {
	manifest := NewManifest("t1", "device", "DEVICE", "big.bin", LayoutFlat)
	manifest.ChunkSize = 4 * 1024 * 1024
	entry := Entry{Type: EntryFile, Size: 4*1024*1024 + 10}
	if got := manifest.ChunkCount(&entry); got != 2 {
		t.Fatalf("expected two chunks, got %d", got)
	}
	if got := manifest.ChunkLength(&entry, 0); got != 4*1024*1024 {
		t.Fatalf("first chunk must be full, got %d", got)
	}
	if got := manifest.ChunkLength(&entry, 1); got != 10 {
		t.Fatalf("last chunk must be the remainder, got %d", got)
	}
	empty := Entry{Type: EntryFile, Size: 0}
	if got := manifest.ChunkCount(&empty); got != 1 {
		t.Fatalf("an empty file still needs one zero-length chunk, got %d", got)
	}
	directory := Entry{Type: EntryDirectory}
	if got := manifest.ChunkCount(&directory); got != 0 {
		t.Fatalf("folders carry no chunks, got %d", got)
	}
}

func TestTaskStates(t *testing.T) {
	if !CanTransition(StateTransferring, StateVerifying) {
		t.Fatal("verification follows transfer")
	}
	if CanTransition(StateTransferring, StateCompleted) {
		t.Fatal("a task may never complete without verification")
	}
	if !CanTransition(StateVerifying, StateCompleted) {
		t.Fatal("completion follows verification")
	}
	if !CanTransition(StateCompleted, StateClipboardReady) {
		t.Fatal("the clipboard is published after completion")
	}
	if CanTransition(StateClipboardReady, StateCompleted) {
		t.Fatal("a published task cannot go backwards")
	}
	if !IsTerminal(StateExpired) || IsTerminal(StateVerifying) {
		t.Fatal("terminal states are explicit")
	}
	if IsKnownState("DONE") {
		t.Fatal("unknown states are refused")
	}
}

func TestSafeJoinRejectsTraversal(t *testing.T) {
	if _, err := SafeJoin("/tmp/root", "a/b.txt", DefaultLimits()); err != nil {
		t.Fatalf("a normal path must join: %v", err)
	}
	if _, err := SafeJoin("/tmp/root", "../escape.txt", DefaultLimits()); err == nil {
		t.Fatal("traversal must be refused at join time too")
	}
}