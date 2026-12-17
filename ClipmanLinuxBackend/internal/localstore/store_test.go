package localstore

import (
	"os"
	"path/filepath"
	"sort"
	"testing"

	"github.com/OnjLouis/Clipman/ClipmanLinuxBackend/internal/clipdb"
	"github.com/OnjLouis/Clipman/ClipmanLinuxBackend/internal/model"
)

func TestLocalStorePasswordlessAndPasswordedRoundTrip(t *testing.T) {
	dir := t.TempDir()
	dbPath := filepath.Join(dir, CanonicalFileName)
	store := New(ModeLocal, dbPath, clipdb.DefaultLimits())

	emptyState, err := store.Read("")
	if err != nil {
		t.Fatalf("Read empty failed: %v", err)
	}
	if emptyState.Exists || len(emptyState.Database.Entries) != 0 {
		t.Fatalf("expected non-existent empty state, got %#v", emptyState)
	}

	mutated, err := store.Mutate("", "", func(db model.Database) (model.Database, error) {
		db.Entries = append(db.Entries, model.Entry{ID: "e1", Text: "hello local", CreatedUnixMs: 1000, LastUsedUnixMs: 1000, ManualOrder: 1})
		return db, nil
	})
	if err != nil {
		t.Fatalf("Mutate passwordless failed: %v", err)
	}
	if !mutated.Exists || mutated.Revision == "" {
		t.Fatalf("expected saved state with revision, got %#v", mutated)
	}
	raw, err := os.ReadFile(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	if clipdb.IsEncrypted(raw) {
		t.Fatal("passwordless database must not be CLIPDB2-encrypted")
	}

	// Re-save with a password -> encrypted CLIPDB2
	savedEnc, err := store.Save(mutated.Database, "secret-pass", nil)
	if err != nil {
		t.Fatalf("Save encrypted failed: %v", err)
	}
	rawEnc, err := os.ReadFile(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	if !clipdb.IsEncrypted(rawEnc) {
		t.Fatal("passworded database must use CLIPDB2 encryption")
	}
	if _, err := store.Read(""); err != clipdb.ErrPasswordRequired {
		t.Fatalf("expected ErrPasswordRequired when opening encrypted DB without password, got %v", err)
	}
	reloaded, err := store.Read("secret-pass")
	if err != nil {
		t.Fatalf("Read encrypted failed: %v", err)
	}
	if reloaded.Revision != savedEnc.Revision || len(reloaded.Database.Entries) != 1 || reloaded.Database.Entries[0].Text != "hello local" {
		t.Fatalf("unexpected reloaded encrypted DB: %#v", reloaded)
	}
}

func TestSharedFolderMergesConflictCopiesAndPreservesLegacyChannelFiles(t *testing.T) {
	dir := t.TempDir()
	dbPath := filepath.Join(dir, CanonicalFileName)
	password := "shared-secret"

	db1 := model.Database{Version: 1, Entries: []model.Entry{{ID: "a", Text: "from laptop", CreatedUnixMs: 1000, LastUsedUnixMs: 1000, ManualOrder: 1}}}
	db2 := model.Database{Version: 1, Entries: []model.Entry{{ID: "b", Text: "from nas", CreatedUnixMs: 2000, LastUsedUnixMs: 2000, ManualOrder: 2}}}
	blob1, err := clipdb.Encode(db1, password, nil)
	if err != nil {
		t.Fatal(err)
	}
	blob2, err := clipdb.Encode(db2, password, blob1)
	if err != nil {
		t.Fatal(err)
	}

	if err := os.WriteFile(dbPath, blob1, 0600); err != nil {
		t.Fatal(err)
	}
	conflictPath := filepath.Join(dir, "clipvault-history (conflicted copy).clipdb")
	if err := os.WriteFile(conflictPath, blob2, 0600); err != nil {
		t.Fatal(err)
	}
	// Legacy channel & rules files must never be modified or deleted.
	legacyChannel := filepath.Join(dir, "clipman-channel-work.clipdb")
	legacyRules := filepath.Join(dir, "clipman-sync-rules.clipdb")
	if err := os.WriteFile(legacyChannel, []byte("legacy-channel"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(legacyRules, []byte("legacy-rules"), 0600); err != nil {
		t.Fatal(err)
	}

	store := New(ModeSharedFolder, dbPath, clipdb.DefaultLimits())
	state, err := store.Read(password)
	if err != nil {
		t.Fatalf("Read shared folder failed: %v", err)
	}
	if len(state.Database.Entries) != 2 {
		t.Fatalf("expected 2 merged entries, got %d", len(state.Database.Entries))
	}
	texts := []string{state.Database.Entries[0].Text, state.Database.Entries[1].Text}
	sort.Strings(texts)
	if texts[0] != "from laptop" || texts[1] != "from nas" {
		t.Fatalf("unexpected merged texts: %v", texts)
	}
	if _, err := os.Stat(conflictPath); !os.IsNotExist(err) {
		t.Fatalf("expected conflict sibling to be cleaned up after merge, stat err = %v", err)
	}
	if data, err := os.ReadFile(legacyChannel); err != nil || string(data) != "legacy-channel" {
		t.Fatalf("legacy channel file was altered: err=%v data=%q", err, string(data))
	}
	if data, err := os.ReadFile(legacyRules); err != nil || string(data) != "legacy-rules" {
		t.Fatalf("legacy rules file was altered: err=%v data=%q", err, string(data))
	}
}

func TestIsConflictSiblingIgnoresNonConflictFiles(t *testing.T) {
	if !IsConflictSibling("clipvault-history (Pixel conflict).clipdb", CanonicalFileName) {
		t.Fatal("expected conflict sibling to match")
	}
	if !IsConflictSibling("clipvault-history (1).clipdb", CanonicalFileName) {
		t.Fatal("expected numbered conflict copy to match")
	}
	for _, nonConflict := range []string{
		CanonicalFileName,
		"clipvault-history-backup.clipdb",
		"clipman-channel-work.clipdb",
		"clipman-sync-rules.clipdb",
	} {
		if IsConflictSibling(nonConflict, CanonicalFileName) {
			t.Fatalf("did not expect %q to be treated as a conflict sibling", nonConflict)
		}
	}
}
